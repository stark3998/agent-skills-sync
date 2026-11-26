"""Central error mapping: every failure leaves the API as ``{"detail", "code", ...}`` JSON (docs/api-errors.md).

`setup_app` (called by app.main for every app.api module) registers handlers for:

- `ApiError` (incl. `CommandError`): its own status, code, detail, extras and headers;
- `HTTPException`: the same shape, with a `code` derived from the status when the raiser gave none;
- `RequestValidationError`: 422 `validation_error` with a readable `detail` and `errors[]` (the submitted input is
  never echoed back); malformed JSON is 400 `invalid_json`;
- known library / infrastructure failures (`to_api_error`): LLM and AI-budget errors, store errors, Google Maps and
  shared-link errors, Azure SDK and httpx transport errors that escaped a route;
- anything else: 500 `internal_error` with a `requestId` that is logged together with the traceback.
"""

from __future__ import annotations

import http
import logging
import re
import uuid
from typing import Any

from fastapi import FastAPI, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from app.config import Settings
from app.core import errors as E
from app.core.error_mapping import mapped_exception_types, to_api_error

log = logging.getLogger(__name__)

#: Default code and sentence per status, for HTTPExceptions raised without a code (or with Starlette's bare phrase).
STATUS_DEFAULTS: dict[int, tuple[str, str]] = {
    400: ("bad_request", "That request isn't valid."),
    401: ("not_authenticated", "Please sign in to continue."),
    403: ("forbidden", "You don't have permission to do that."),
    404: ("not_found", "That couldn't be found."),
    405: ("method_not_allowed", "That action isn't supported here."),
    409: ("conflict", "That conflicts with a change made elsewhere. Refresh and try again."),
    410: ("gone", "That is no longer available."),
    412: ("precondition_failed", "That changed in the meantime. Refresh and try again."),
    413: ("payload_too_large", "That's too large to send."),
    415: ("unsupported_media_type", "That file type isn't supported."),
    422: ("invalid_request", "Some of the information sent isn't valid."),
    429: ("rate_limited", "You're going a bit fast. Please wait a moment and try again."),
    500: ("internal_error", E.ApiError.detail),
    502: ("upstream_unavailable", E.UpstreamUnavailable.detail),
    503: ("service_unavailable", E.ServiceUnavailable.detail),
    504: ("timeout", "That took too long. Please try again."),
}

#: The error whose sentence an uncoded HTTPException with a `Retry-After` header gets, so it states that wait.
_WAIT_ERRORS: dict[int, type[E.ApiError]] = {
    429: E.RateLimited,
    502: E.UpstreamUnavailable,
    503: E.ServiceUnavailable,
}

_LOC_ROOTS = {"body", "query", "path", "header", "cookie"}


def _json(status: int, body: dict[str, Any], headers: dict[str, str] | None = None) -> JSONResponse:
    return JSONResponse(status_code=status, content=jsonable_encoder(body), headers=headers or None)


def error_response(exc: E.ApiError) -> JSONResponse:
    """The JSON response for an `ApiError` (also used by routes that build error responses themselves)."""
    return _json(exc.status_code, exc.body(), exc.headers)


async def _on_api_error(request: Request, exc: Exception) -> JSONResponse:
    assert isinstance(exc, E.ApiError)
    return error_response(exc)


async def _on_http_exception(request: Request, exc: Exception) -> JSONResponse:
    assert isinstance(exc, StarletteHTTPException)
    status = exc.status_code
    default_code, default_detail = STATUS_DEFAULTS.get(
        status, ("internal_error" if status >= 500 else "error", E.ApiError.detail if status >= 500 else "")
    )
    headers = dict(exc.headers or {})
    raw = exc.detail
    if isinstance(raw, dict):
        extra = dict(raw)
        text = extra.pop("detail", None) or extra.pop("message", None)
        code = extra.pop("code", None) or default_code
    else:
        extra, text, code = {}, raw, default_code
    retry = headers.get("Retry-After") or headers.get("retry-after")
    seconds = int(retry) if retry and retry.isascii() and retry.isdigit() else None
    if not isinstance(text, str) or not text.strip() or _is_status_phrase(text, status):
        wait_error = _WAIT_ERRORS.get(status)
        if seconds and wait_error is not None:  # the default sentence says how long to wait, as `retryAfter` does
            text = wait_error(retry_after=seconds).detail
        else:
            text = default_detail or "That request couldn't be completed."
    body: dict[str, Any] = {"detail": text, "code": code, **extra}
    if seconds is not None:
        body.setdefault("retryAfter", seconds)
    return _json(status, body, headers)


def _is_status_phrase(text: str, status: int) -> bool:
    try:
        return text.strip().lower() == http.HTTPStatus(status).phrase.lower()
    except ValueError:
        return False


# --- request validation -------------------------------------------------------------------------------------------


def _label(loc: list[Any]) -> str:
    name = next((p for p in reversed(loc) if isinstance(p, str)), "")
    if not name:
        return "This value"
    words = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", name).replace("_", " ").strip()
    return words[:1].upper() + words[1:].lower()


def _number(value: Any) -> str:
    return f"{value:,}" if isinstance(value, int) else str(value)


def _sentence(text: str) -> str:
    text = text.strip()
    return text if text.endswith((".", "!", "?")) else text + "."


def field_message(err: dict[str, Any]) -> tuple[str, str]:
    """(dotted field path, user-facing sentence) for one pydantic error, without the submitted input."""
    loc = [p for p in err.get("loc", ()) if not (isinstance(p, str) and p in _LOC_ROOTS)]
    field = ".".join(str(p) for p in loc)
    label = _label(loc)
    kind = str(err.get("type", ""))
    ctx = err.get("ctx") or {}
    if kind == "missing":
        return field, f"{label} is required."
    if kind == "string_too_long":
        return field, f"{label} is too long (at most {_number(ctx.get('max_length'))} characters)."
    if kind == "string_too_short":
        min_length = ctx.get("min_length")
        if min_length in (None, 1):
            return field, f"{label} can't be empty."
        return field, f"{label} is too short (at least {_number(min_length)} characters)."
    if kind == "too_long":
        return field, f"{label} has too many entries (at most {_number(ctx.get('max_length'))})."
    if kind == "too_short":
        return field, f"{label} needs at least {_number(ctx.get('min_length'))} entries."
    if kind in ("value_error", "assertion_error"):
        # A validator's own text may contain the submitted value (`ValueError(f"... {v!r}")`) or developer wording:
        # only known messages are shown, as their sentence (`app.core.errors.VALIDATOR_SENTENCES`).
        return field, E.validator_sentence(str(err.get("msg") or "")) or f"{label} isn't valid."
    msg = str(err.get("msg") or "Invalid value")
    if msg.startswith("Input should"):
        return field, _sentence(f"{label} should{msg[len('Input should'):]}")
    if msg.startswith("Input "):
        return field, _sentence(f"{label} {msg[len('Input '):]}")
    return field, _sentence(msg[:1].upper() + msg[1:])


async def _on_validation_error(request: Request, exc: Exception) -> JSONResponse:
    assert isinstance(exc, RequestValidationError)
    raw = list(exc.errors())
    if any(e.get("type") == "json_invalid" for e in raw):
        return error_response(E.BadRequest("The request body isn't valid JSON.", code="invalid_json"))
    errors = []
    for err in raw:
        field, message = field_message(err)
        errors.append({"field": field, "message": message, "type": str(err.get("type", ""))})
    detail = errors[0]["message"] if errors else E.ValidationFailed.detail
    if len(errors) > 1:
        detail += f" ({len(errors) - 1} more problem{'s' if len(errors) > 2 else ''} in this request.)"
    return error_response(E.ValidationFailed(detail, errors=errors))


# --- library / infrastructure failures ----------------------------------------------------------------------------


async def _on_mapped(request: Request, exc: Exception) -> JSONResponse:
    api = to_api_error(exc)
    if api is None:  # pragma: no cover - registered types always map
        return await _on_unexpected(request, exc)
    log.warning(
        "%s %s -> %s %s (%s: %s)",
        request.method, request.url.path, api.status_code, api.code, type(exc).__name__, str(exc)[:300],
    )
    return error_response(api)


async def _on_unexpected(request: Request, exc: Exception) -> JSONResponse:
    api = to_api_error(exc)
    if api is not None:
        return await _on_mapped(request, exc)
    request_id = uuid.uuid4().hex[:12]
    log.error("unhandled error on %s %s [requestId=%s]", request.method, request.url.path, request_id, exc_info=exc)
    body = E.ApiError(requestId=request_id).body()
    return _json(500, body, {"X-Request-ID": request_id})


def setup_app(app: FastAPI, settings: Settings) -> None:
    """Register the central handlers (see module docstring)."""
    app.add_exception_handler(E.ApiError, _on_api_error)
    app.add_exception_handler(StarletteHTTPException, _on_http_exception)
    app.add_exception_handler(RequestValidationError, _on_validation_error)
    for exc_type in mapped_exception_types():
        app.add_exception_handler(exc_type, _on_mapped)
    app.add_exception_handler(Exception, _on_unexpected)
