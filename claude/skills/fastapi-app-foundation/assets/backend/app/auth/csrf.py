# backend/app/auth/csrf.py
"""CSRF protection for cookie-authenticated, state-changing requests (pure ASGI middleware).

A POST/PUT/PATCH/DELETE that carries the session cookie is allowed only if
  * its Origin (or, absent Origin, its Referer) is the origin the request was addressed to (same-origin, on whatever
    domain serves the app: `app.core.urls.request_origins`) or one of `allowed_origins` (the configured base URL), or
  * it sends `X-Requested-With: fetch` (a custom header forces a CORS preflight cross-site).
Exempt: requests with `Authorization: Bearer ...` (no ambient credentials), requests without the session
cookie (nothing to forge), and explicitly exempt paths (e.g. the Telegram webhook, which has its own secret).
Refused requests get 403 `{"detail": ..., "code": "csrf_failed"}` (docs/api-errors.md).
"""

from __future__ import annotations

import json
from collections.abc import Iterable

from starlette.datastructures import Headers
from starlette.requests import cookie_parser
from starlette.types import ASGIApp, Receive, Scope, Send

from app.core.errors import Forbidden
from app.core.urls import origin_of, request_origins

UNSAFE_METHODS = frozenset({"POST", "PUT", "PATCH", "DELETE"})

_CSRF_FAILED_BODY = json.dumps(
    Forbidden("Your request couldn't be verified. Reload the page and try again.", code="csrf_failed").body()
).encode()


class CsrfMiddleware:
    def __init__(
        self,
        app: ASGIApp,
        *,
        allowed_origins: Iterable[str],
        cookie_name: str,
        exempt_paths: Iterable[str] = (),
    ) -> None:
        self.app = app
        self.allowed = {o for o in (origin_of(u) for u in allowed_origins) if o}
        self.cookie_name = cookie_name
        self.exempt = {p.rstrip("/") for p in exempt_paths}

    def _is_allowed(self, scope: Scope) -> bool:
        headers = Headers(scope=scope)
        if headers.get("authorization", "").lower().startswith("bearer "):
            return True
        if self.cookie_name not in cookie_parser(headers.get("cookie", "")):
            return True
        if headers.get("x-requested-with", "").lower() == "fetch":
            return True
        origin = headers.get("origin")
        source = origin_of(origin) if origin is not None else origin_of(headers.get("referer"))
        return source is not None and (source in self.allowed or source in request_origins(scope))

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if (
            scope["type"] == "http"
            and scope.get("method", "GET").upper() in UNSAFE_METHODS
            and scope.get("path", "").rstrip("/") not in self.exempt
            and not self._is_allowed(scope)
        ):
            body = _CSRF_FAILED_BODY
            await send(
                {
                    "type": "http.response.start",
                    "status": 403,
                    "headers": [
                        (b"content-type", b"application/json"),
                        (b"content-length", str(len(body)).encode()),
                    ],
                }
            )
            await send({"type": "http.response.body", "body": body})
            return
        await self.app(scope, receive, send)
