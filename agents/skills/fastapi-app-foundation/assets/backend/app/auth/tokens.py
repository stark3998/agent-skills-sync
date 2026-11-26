# backend/app/auth/tokens.py
"""App-issued tokens for native (iOS) clients.

* Access token: HS256 JWT signed with `settings.jwt_secret`, 15 min, claims sub=userId, typ=access.
* Refresh token: opaque 32-byte urlsafe string. Stored only as sha256 in the users container:
    - `rt_<sha256>`  type=refresh_token  (one per issued token; rotated on every refresh)
    - `rtf_<family>` type=refresh_family (one per device login; revoked on logout or token reuse)
  Both docs live in their own logical partition (users pk = /id), so every lookup is a point read.
  `ttl` lets Cosmos purge them (requires default TTL enabled on the users container, e.g. -1).
"""

from __future__ import annotations

import hashlib
import logging
import secrets
from datetime import datetime, timedelta

import jwt

from app.config import Settings
from app.db.errors import NotFound, PreconditionFailed
from app.models.base import new_id, utc_now
from app.models.users import RefreshFamilyDoc, RefreshTokenDoc
from app.services import Services

log = logging.getLogger(__name__)

ACCESS_TTL = timedelta(minutes=15)
REFRESH_TTL = timedelta(days=60)
_TTL_GRACE = timedelta(days=1)
ISSUER = "roadtrip-copilot"
AUDIENCE = "roadtrip-copilot-api"


class InvalidToken(Exception):
    """Token is missing, malformed, expired, revoked or otherwise unusable (→ HTTP 401)."""


class TokenExpired(InvalidToken):
    """The access token is well-formed and genuine but past its expiry (→ 401 `token_expired`: refresh it)."""


def hash_token(token: str) -> str:
    """sha256 hex digest used for refresh tokens and invite tokens."""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _strip_system(doc: dict) -> dict:
    return {k: v for k, v in doc.items() if not k.startswith("_")}


def _ttl_seconds() -> int:
    return int((REFRESH_TTL + _TTL_GRACE).total_seconds())


# ---------------------------------------------------------------- access tokens


def issue_access_token(settings: Settings, user_id: str, *, now: datetime | None = None) -> tuple[str, int]:
    """Return (jwt, expires_in_seconds)."""
    now = now or utc_now()
    claims = {
        "sub": user_id,
        "typ": "access",
        "iss": ISSUER,
        "aud": AUDIENCE,
        "iat": int(now.timestamp()),
        "exp": int((now + ACCESS_TTL).timestamp()),
        "jti": secrets.token_hex(8),
    }
    return jwt.encode(claims, settings.jwt_secret, algorithm="HS256"), int(ACCESS_TTL.total_seconds())


def decode_access_token(settings: Settings, token: str) -> str:
    """Validate an access JWT and return the user id. Raises InvalidToken (TokenExpired once it has expired)."""
    try:
        claims = jwt.decode(
            token,
            settings.jwt_secret,
            algorithms=["HS256"],
            audience=AUDIENCE,
            issuer=ISSUER,
            options={"require": ["exp", "iat", "sub", "typ", "iss", "aud"]},
            leeway=10,
        )
    except jwt.ExpiredSignatureError as e:
        raise TokenExpired(str(e)) from e
    except jwt.PyJWTError as e:
        raise InvalidToken(str(e)) from e
    if claims.get("typ") != "access" or not isinstance(claims.get("sub"), str):
        raise InvalidToken("not an access token")
    return claims["sub"]


# ---------------------------------------------------------------- refresh tokens


async def issue_refresh_token(services: Services, user_id: str, *, family_id: str | None = None) -> str:
    """Create a new refresh token (and its family on first issue). Returns the raw token."""
    now = utc_now()
    users = services.store.users
    if family_id is None:
        family_id = new_id()
        family = RefreshFamilyDoc(id=f"rtf_{family_id}", userId=user_id, ttl=_ttl_seconds())
        await users.create(family.to_doc())
    else:
        fam = await users.get(f"rtf_{family_id}", f"rtf_{family_id}")
        if fam is not None:  # slide the family's ttl forward with each rotation
            await users.upsert({**_strip_system(fam), "updatedAt": now.isoformat(), "ttl": _ttl_seconds()})
    raw = secrets.token_urlsafe(32)
    doc = RefreshTokenDoc(
        id=f"rt_{hash_token(raw)}",
        userId=user_id,
        familyId=family_id,
        expiresAt=now + REFRESH_TTL,
        ttl=_ttl_seconds(),
    )
    await users.create(doc.to_doc())
    return raw


async def _revoke_family(services: Services, family_id: str) -> None:
    users = services.store.users
    fam = await users.get(f"rtf_{family_id}", f"rtf_{family_id}")
    if fam is None or fam.get("revoked"):
        return
    now = utc_now().isoformat()
    await users.upsert({**_strip_system(fam), "revoked": True, "revokedAt": now, "updatedAt": now})


async def rotate_refresh_token(services: Services, raw: str) -> tuple[str, str]:
    """Exchange a refresh token for a new one. Returns (user_id, new_raw_token).

    Presenting an already-rotated/revoked token is treated as theft: the whole family is revoked.
    """
    users = services.store.users
    doc_id = f"rt_{hash_token(raw)}"
    doc = await users.get(doc_id, doc_id)
    if doc is None or doc.get("type") != "refresh_token":
        raise InvalidToken("unknown refresh token")
    family_id = str(doc["familyId"])
    fam = await users.get(f"rtf_{family_id}", f"rtf_{family_id}")
    if fam is None or fam.get("revoked"):
        raise InvalidToken("refresh session revoked")
    if doc.get("revoked"):
        log.warning("refresh token reuse detected; revoking family for user %s", doc.get("userId"))
        await _revoke_family(services, family_id)
        raise InvalidToken("refresh token reuse")
    if datetime.fromisoformat(str(doc["expiresAt"])) <= utc_now():
        raise InvalidToken("refresh token expired")

    user_id = str(doc["userId"])
    now = utc_now().isoformat()
    new_raw = secrets.token_urlsafe(32)
    try:
        await users.replace(
            {
                **_strip_system(doc),
                "revoked": True,
                "revokedAt": now,
                "updatedAt": now,
                "replacedBy": f"rt_{hash_token(new_raw)}",
            },
            if_match=doc.get("_etag"),
        )
    except (PreconditionFailed, NotFound) as e:  # concurrent use of the same token => treat as reuse
        await _revoke_family(services, family_id)
        raise InvalidToken("refresh token reuse") from e

    new_doc = RefreshTokenDoc(
        id=f"rt_{hash_token(new_raw)}",
        userId=user_id,
        familyId=family_id,
        expiresAt=utc_now() + REFRESH_TTL,
        ttl=_ttl_seconds(),
    )
    await users.create(new_doc.to_doc())
    await users.upsert({**_strip_system(fam), "updatedAt": now, "ttl": _ttl_seconds()})
    return user_id, new_raw


async def revoke_refresh_token(services: Services, raw: str) -> None:
    """Logout: revoke the token's whole family. Unknown tokens are ignored (idempotent)."""
    users = services.store.users
    doc_id = f"rt_{hash_token(raw)}"
    doc = await users.get(doc_id, doc_id)
    if doc is None or doc.get("type") != "refresh_token":
        return
    await _revoke_family(services, str(doc["familyId"]))
