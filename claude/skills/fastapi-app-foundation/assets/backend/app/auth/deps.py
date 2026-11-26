"""Authentication & trip RBAC dependencies.

CONTRACT (other modules depend on these exact names/signatures):
  CurrentUser            dataclass(id, email, name, picture)
  TripAccess             dataclass(user: CurrentUser, trip_id: str, role: Role)
  current_user(request)  FastAPI dependency -> CurrentUser (401 if not signed in). Accepts session cookie OR
                         `Authorization: Bearer <app JWT>` (iOS native).
  optional_user(request) -> CurrentUser | None
  require_trip_role(min_role: Role, *, forbidden: str | None = None)
                         -> dependency returning TripAccess for path param `tripId`
                         (404 `trip_not_found` if trip missing or caller not an approved member; 403 `forbidden`
                         if role too low, with `forbidden` as the detail when given).

Tests in other modules may bypass auth with:
  app.dependency_overrides[current_user] = lambda: CurrentUser(id="u1", email="a@b.c", name="A", picture=None)
(`require_trip_role` resolves the user through `Depends(current_user)`, so the override applies there too; the
overridden user still needs an approved member doc — see tests/authutil.py.)

Which token is validated: the app's own HS256 access JWT (issued by POST /api/auth/native or /api/auth/refresh,
15 min, `typ=access`) — never a Google token. Expired/invalid tokens → 401 with WWW-Authenticate so clients refresh
(codes `token_expired` / `invalid_token`; no credentials at all → `not_authenticated`; see app/auth/errors.py).
After a successful check, `request.state.auth_method` is "bearer" or "cookie" and `request.state.trip` holds the
trip doc loaded by `require_trip_role`.
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass

from fastapi import Depends, Request

from app.auth.errors import (
    ACCOUNT_GONE,
    AccessTokenExpired,
    InvalidAccessToken,
    NotSignedIn,
    TripNotFound,
    role_forbidden,
)
from app.auth.tokens import InvalidToken, TokenExpired, decode_access_token
from app.auth.users import get_user
from app.core.errors import NotAuthenticated
from app.db.store import is_valid_id
from app.models.base import Role

log = logging.getLogger(__name__)

SESSION_USER_KEY = "uid"


@dataclass(frozen=True)
class CurrentUser:
    id: str
    email: str
    name: str | None = None
    picture: str | None = None


@dataclass(frozen=True)
class TripAccess:
    user: CurrentUser
    trip_id: str
    role: Role

    @property
    def can_edit(self) -> bool:
        return self.role.at_least(Role.editor)


def user_from_doc(doc: dict) -> CurrentUser:
    """Convert a stored user doc into the request-scoped CurrentUser."""
    return CurrentUser(id=doc["id"], email=doc["email"], name=doc.get("name"), picture=doc.get("picture"))


async def current_user(request: Request) -> CurrentUser:
    """Resolve the caller from `Authorization: Bearer <access JWT>` (preferred if present) or the session cookie."""
    cached = getattr(request.state, "rtc_user", None)
    if isinstance(cached, CurrentUser):
        return cached
    services = request.app.state.services

    auth = request.headers.get("authorization")
    if auth:
        scheme, _, token = auth.partition(" ")
        if scheme.lower() != "bearer" or not token.strip():
            raise InvalidAccessToken()
        try:
            user_id = decode_access_token(services.settings, token.strip())
        except TokenExpired as e:
            raise AccessTokenExpired() from e
        except InvalidToken as e:
            raise InvalidAccessToken() from e
        method = "bearer"
    else:
        session = request.session if "session" in request.scope else {}
        user_id = session.get(SESSION_USER_KEY)
        if not isinstance(user_id, str) or not user_id:
            raise NotSignedIn()
        method = "cookie"

    doc = await get_user(services, user_id)
    if doc is None:
        if method == "cookie":
            request.session.clear()
            raise NotSignedIn(ACCOUNT_GONE)
        raise InvalidAccessToken(ACCOUNT_GONE)

    user = user_from_doc(doc)
    request.state.rtc_user = user
    request.state.auth_method = method
    return user


async def optional_user(request: Request) -> CurrentUser | None:
    """The signed-in user, or None when there are no (valid) credentials. Outages still raise."""
    try:
        return await current_user(request)
    except NotAuthenticated:
        return None


def require_trip_role(min_role: Role, *, forbidden: str | None = None):
    """Dependency factory: caller must be an APPROVED member of path param `tripId` with role >= min_role.

    Missing trip / non-member / pending / revoked → 404 `trip_not_found` (existence is not leaked); role too low →
    403 `forbidden` with `requiredRole`/`role` extras. `forbidden` overrides the generic 403 sentence, e.g.
    "You need editor access to add confirmations."
    """
    needed = Role(min_role)

    async def _dep(
        tripId: str,  # noqa: N803
        request: Request,
        user: CurrentUser = Depends(current_user),
    ) -> TripAccess:
        if not is_valid_id(
            tripId
        ):  # e.g. a mangled link: never a valid trip, and Cosmos would reject the read
            raise TripNotFound()
        trips = request.app.state.services.store.trips
        trip, member = await asyncio.gather(trips.get(tripId, tripId), trips.get(f"member_{user.id}", tripId))
        if (
            trip is None
            or trip.get("type") != "trip"
            or member is None
            or member.get("type") != "member"
            or member.get("status") != "approved"
        ):
            raise TripNotFound()
        try:
            role = Role(member.get("role"))
        except ValueError as e:
            log.warning(
                "member doc with an unknown role (trip %s, user %s); treated as no access", tripId, user.id
            )
            raise TripNotFound() from e
        if not role.at_least(needed):
            raise role_forbidden(needed, role, forbidden)
        request.state.trip = trip
        return TripAccess(user=user, trip_id=tripId, role=role)

    return _dep
