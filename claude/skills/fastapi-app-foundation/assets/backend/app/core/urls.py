"""Public URLs taken from the request itself, so the app follows whatever domain it is served on.

The web app answers on every hostname routed to it: the Container Apps default FQDN, a custom domain, or localhost.
Nothing that runs inside a request uses a configured or hardcoded host:
  * redirects are relative (`/t/<tripId>/today`, `/login?error=...`), so the browser stays on its current host;
  * absolute URLs a client needs (the Google OAuth callback, invite and location-ingest links) come from
    `public_url(request, path)`;
  * CSRF accepts the request's own origin (`request_origins`).
`Settings.base_url` is only for links sent outside any request: email, SMS, Telegram and APNs notifications, and the
Telegram webhook registration.

The scheme comes from the ASGI scope; behind the Container Apps ingress, uvicorn's `--proxy-headers` sets it from
`X-Forwarded-Proto`. The host is `X-Forwarded-Host` (its first value) when a proxy in front sets it, else `Host`.
Trusting either is safe: a forged host only changes the links in the forger's own response, Google refuses callback
URLs that aren't registered on the OAuth client, and a browser can't send another site's `Host` or a custom
`X-Forwarded-Host` cross-site (the latter needs a CORS preflight the app never grants), so CSRF can't use them.
"""

from __future__ import annotations

import re
from urllib.parse import urlsplit

from starlette.datastructures import Headers
from starlette.requests import HTTPConnection
from starlette.types import Scope

# hostname, IPv4 or [IPv6], optional port. Anything else (paths, credentials, spaces) is not a usable host.
_LABEL = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
_HOST = re.compile(rf"^(?:{_LABEL}(?:\.{_LABEL})*|\[[0-9a-f:.]+\])(?::\d{{1,5}})?$")
_SCHEMES = {"http": "http", "https": "https", "ws": "http", "wss": "https"}


def origin_of(url: str | None) -> str | None:
    """Normalise a URL to `scheme://host[:port]` (default ports dropped); None if not an absolute http(s) URL."""
    if not url or url == "null":
        return None
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return None
    default = 443 if parts.scheme == "https" else 80
    host = parts.hostname.lower()
    if ":" in host:  # IPv6 literal
        host = f"[{host}]"
    return f"{parts.scheme}://{host}" if port in (None, default) else f"{parts.scheme}://{host}:{port}"


def _host(value: str | None) -> str | None:
    if not value:
        return None
    host = value.split(",", 1)[0].strip().lower()
    return host if len(host) <= 255 and _HOST.match(host) else None


def request_origins(scope: Scope) -> list[str]:
    """The origins this request was addressed to, most specific first: the `X-Forwarded-Host` origin (if a proxy in
    front set one), then the `Host` origin. Normalised like `origin_of`; empty without a usable host."""
    headers = Headers(scope=scope)
    scheme = _SCHEMES.get(str(scope.get("scheme", "http")).lower(), "http")
    origins: list[str] = []
    for host in (_host(headers.get("x-forwarded-host")), _host(headers.get("host"))):
        origin = origin_of(f"{scheme}://{host}") if host else None
        if origin and origin not in origins:
            origins.append(origin)
    return origins


def public_origin(conn: HTTPConnection) -> str:
    """`scheme://host[:port]` the client used for this request (see the module docstring)."""
    origins = request_origins(conn.scope)
    if origins:
        return origins[0]
    base = conn.base_url  # no usable Host: the server address (base_url also carries root_path, so drop it)
    return f"{base.scheme}://{base.netloc}"


def public_url(conn: HTTPConnection, path: str) -> str:
    """Absolute URL of an app path (`/join/...`) on the host the client used for this request."""
    root = str(conn.scope.get("root_path") or "").rstrip("/")
    return f"{public_origin(conn)}{root}/{path.lstrip('/')}"
