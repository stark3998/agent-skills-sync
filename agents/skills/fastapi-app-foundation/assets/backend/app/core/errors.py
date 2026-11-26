"""One JSON error contract for every API failure (see docs/api-errors.md).

Every non-2xx JSON response is ``{"detail": <user-facing sentence>, "code": <snake_case>, ...extras}``:

- ``detail`` is a complete sentence a user can act on: no exception names, library messages, ids or API recipes.
- ``code`` is stable and machine-readable; clients branch on it (never on ``detail`` text).
- extras: ``retryAfter`` (seconds, mirrored in the ``Retry-After`` header) when waiting helps, ``errors`` for
  request validation, ``requestId`` for unexpected 500s, plus endpoint-specific fields (e.g. ``latestVersion``).

Raise :class:`ApiError` (or a subclass) from routes and domain code. ``app/api/errors.py`` maps it, and every
library / infrastructure exception that would otherwise escape as a bare 500, onto this contract.
"""

from __future__ import annotations

import math
from datetime import UTC, datetime, timedelta
from typing import Any


class ApiError(Exception):
    """An error with an HTTP status, a stable ``code`` and a user-facing ``detail``.

    Subclasses set class-level defaults; instances may override any of them. ``extra`` keys are merged into the
    JSON body (camelCase, JSON-serialisable).

    A default sentence that asks people to wait comes in two forms: ``detail`` promises no particular time ("Please
    try again in a moment.") and ``wait_detail`` states the wait, with ``{wait}`` filled in by :func:`wait_phrase`.
    Raised with a ``retry_after`` and no ``detail`` of its own, the error uses ``wait_detail``, so the sentence always
    says the same wait as ``retryAfter`` (clients show ``detail`` as-is and count Retry down from ``retryAfter``). A
    subclass that sets its own ``detail`` never inherits a parent's ``wait_detail``: it would say something else.
    """

    status_code: int = 500
    code: str = "internal_error"
    detail: str = "Something went wrong on our side. Please try again in a moment."
    wait_detail: str | None = "Something went wrong on our side. Please try again in {wait}."

    def __init_subclass__(cls, **kwargs: Any) -> None:
        super().__init_subclass__(**kwargs)
        if "detail" in cls.__dict__ and "wait_detail" not in cls.__dict__:
            cls.wait_detail = None

    def __init__(
        self,
        detail: str | None = None,
        *,
        code: str | None = None,
        status_code: int | None = None,
        headers: dict[str, str] | None = None,
        retry_after: float | None = None,
        **extra: Any,
    ) -> None:
        seconds = max(1, math.ceil(retry_after)) if retry_after is not None else None
        if not detail and seconds is not None and self.wait_detail:
            detail = self.wait_detail.format(wait=wait_phrase(seconds))
        self.detail = detail or type(self).detail
        if code is not None:
            self.code = code
        if status_code is not None:
            self.status_code = status_code
        self.headers: dict[str, str] = dict(headers or {})
        self.extra: dict[str, Any] = dict(extra)
        if seconds is not None:
            self.extra["retryAfter"] = seconds
            self.headers.setdefault("Retry-After", str(seconds))
        super().__init__(self.detail)

    def body(self) -> dict[str, Any]:
        """JSON error body."""
        return {"detail": self.detail, "code": self.code, **self.extra}


# --- common failures ----------------------------------------------------------------------------------------------


class BadRequest(ApiError):
    status_code = 400
    code = "bad_request"
    detail = "That request isn't valid."


class ValidationFailed(ApiError):
    status_code = 422
    code = "validation_error"
    detail = "Some of the information sent isn't valid."


class NotAuthenticated(ApiError):
    status_code = 401
    code = "not_authenticated"
    detail = "Please sign in to continue."


class Forbidden(ApiError):
    status_code = 403
    code = "forbidden"
    detail = "You don't have permission to do that."


class NotFoundError(ApiError):
    status_code = 404
    code = "not_found"
    detail = "That no longer exists."


class ConflictError(ApiError):
    status_code = 409
    code = "concurrent_modification"
    detail = "Someone else changed this at the same time. Refresh and try again."


class RateLimited(ApiError):
    status_code = 429
    code = "rate_limited"
    detail = "You're going a bit fast. Please wait a moment and try again."
    wait_detail = "You're going a bit fast. Try again in {wait}."


class ServiceUnavailable(ApiError):
    status_code = 503
    code = "service_unavailable"
    detail = "A service RoadTrip depends on is unavailable right now. Please try again in a moment."
    wait_detail = "A service RoadTrip depends on is unavailable right now. Please try again in {wait}."


class StorageUnavailable(ServiceUnavailable):
    code = "storage_unavailable"
    detail = "RoadTrip's database is busy or unavailable right now. Please try again in a moment."
    wait_detail = "RoadTrip's database is busy or unavailable right now. Please try again in {wait}."


class UpstreamUnavailable(ApiError):
    status_code = 502
    code = "upstream_unavailable"
    detail = "An outside service RoadTrip depends on didn't respond. Please try again in a moment."
    wait_detail = "An outside service RoadTrip depends on didn't respond. Please try again in {wait}."


# --- AI assistant (Microsoft Foundry) ----------------------------------------------------------------------------


class AssistantUnavailable(ServiceUnavailable):
    code = "ai_unavailable"
    detail = "The trip assistant is unavailable right now. Please try again in a moment."
    wait_detail = "The trip assistant is unavailable right now. Please try again in {wait}."


class AssistantAuthFailed(ServiceUnavailable):
    """The backend can't authenticate to the AI service (expired `az login`, missing role, bad key)."""

    code = "ai_auth_failed"
    detail = (
        "The trip assistant can't reach its AI service right now. Try again later, or make the change by hand."
    )


class AssistantRateLimited(ServiceUnavailable):
    """The AI service is throttling. `retry_after` is its own Retry-After, so the detail states that wait."""

    code = "ai_rate_limited"
    detail = "The trip assistant is busy right now. Please try again in a moment."
    wait_detail = "The trip assistant is busy right now. Please try again in {wait}."


class AssistantTimeout(ApiError):
    status_code = 504
    code = "ai_timeout"
    detail = "The trip assistant took too long to answer. Please try again."


class AssistantOutputInvalid(ApiError):
    status_code = 502
    code = "ai_output_invalid"
    detail = "The trip assistant gave an answer RoadTrip couldn't use. Try rephrasing your request."


class AssistantInputRejected(ApiError):
    status_code = 422
    code = "ai_input_rejected"
    detail = "The trip assistant couldn't process that request. Try rephrasing it."


class AssistantBudgetExceeded(ApiError):
    """The daily AI budget is used up. With `retry_after` the detail says how long until it resets."""

    status_code = 429
    code = "ai_budget_exceeded"
    detail = "The trip assistant has used up its daily AI budget. Until it resets, make the change by hand."

    def __init__(self, detail: str | None = None, **kwargs: Any) -> None:
        retry_after = kwargs.get("retry_after")
        if detail is None and retry_after is not None:
            detail = daily_cap_detail(
                "The trip assistant has used up its daily AI budget", retry_after, "make the change by hand"
            )
        super().__init__(detail, **kwargs)


# --- Google Maps / shared links ----------------------------------------------------------------------------------


class MapsUnavailable(UpstreamUnavailable):
    code = "maps_unavailable"
    detail = "Google Maps didn't respond. Please try again in a moment."
    wait_detail = "Google Maps didn't respond. Please try again in {wait}."


class MapsNotConfiguredError(ServiceUnavailable):
    code = "maps_not_configured"
    detail = (
        "Google Maps isn't set up on this server, so RoadTrip can't look up that place. "
        "Share a link with a dropped pin, or add the stop by hand."
    )


class MapsQuotaExceeded(ServiceUnavailable):
    """The daily Google Maps soft cap is reached. With `retry_after` the detail says how long until it resets."""

    code = "maps_quota_exceeded"
    detail = "Google Maps lookups have hit the daily limit. Until it resets, share a link with a dropped pin."

    def __init__(self, detail: str | None = None, **kwargs: Any) -> None:
        retry_after = kwargs.get("retry_after")
        if detail is None and retry_after is not None:
            detail = daily_cap_detail(
                "Google Maps lookups have hit the daily limit", retry_after, "share a link with a dropped pin"
            )
        super().__init__(detail, **kwargs)


class UnresolvableLink(ApiError):
    status_code = 422
    code = "unresolvable_link"
    detail = "Couldn't open that Maps link. Open the place in Google Maps and share it again."


class UnsupportedLinkError(ApiError):
    status_code = 422
    code = "unsupported_link"
    detail = "Only Google Maps and Apple Maps links can be added. Open the place in Google Maps and share it from there."


class LinkExpansionFailed(UpstreamUnavailable):
    code = "link_expansion_failed"
    detail = (
        "Couldn't open that short Maps link right now. Try again in a moment, or share the full Google Maps link."
    )
    wait_detail = (
        "Couldn't open that short Maps link right now. Try again in {wait}, or share the full Google Maps link."
    )


# --- helpers ------------------------------------------------------------------------------------------------------


def seconds_until_utc_midnight(now: datetime | None = None) -> int:
    """Seconds until the next UTC day starts (daily budgets and quotas reset then)."""
    now = (now or datetime.now(UTC)).astimezone(UTC)
    midnight = (now + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
    return max(1, math.ceil((midnight - now).total_seconds()))


def wait_phrase(seconds: float) -> str:
    """How long a wait is, for a `detail`: '1 second', '60 seconds', 'about 12 minutes', 'about 5 hours'.

    Details state the wait themselves and clients show them as they are (`retryAfter` drives countdowns only), so a
    sentence that asks people to wait builds it from the same `retry_after` (`ApiError.wait_detail`).
    """
    s = max(1, math.ceil(seconds))
    if s < 90:  # rate-limit windows are a minute: exact seconds
        return f"{s} second{'s' if s != 1 else ''}"
    minutes = round(s / 60)
    if minutes < 60:
        return f"about {minutes} minutes"
    hours = round(s / 3600)
    return "about an hour" if hours == 1 else f"about {hours} hours"


def daily_cap_detail(used_up: str, retry_after: float, meanwhile: str) -> str:
    """'<used_up>, which resets in about 5 hours. Until then, <meanwhile>.' for a daily cap.

    Daily caps reset at UTC midnight, which is late afternoon or evening in the US, so the wait is worked out from
    `retry_after`: "try again tomorrow" would be wrong for most of the day.
    """
    return f"{used_up}, which resets in {wait_phrase(retry_after)}. Until then, {meanwhile}."


# --- request validation -------------------------------------------------------------------------------------------

#: Messages of pydantic validators (`ValueError` / `assert`) that may be shown to people, keyed by how they start,
#: with the sentence to show. A validator's own text is never shown: it may contain the submitted value or developer
#: wording. Any other validator failure reads "<Field> isn't valid." (`app/api/errors.py`), or "That change isn't
#: valid: <the field> isn't valid." inside an itinerary op (`app/commands/humanize.py`). Keep validator messages free
#: of the submitted value anyway: they also reach the logs and the agents' tool loop.
VALIDATOR_SENTENCES: tuple[tuple[str, str], ...] = (
    # itinerary ops and models (app.itinerary.ops, app.models.itinerary)
    ("give afterStopId or index, not both", "It gives two different positions for the new stop."),
    ("give exactly one of toIndex or afterStopId", "It needs exactly one new position for the stop."),
    ("unknown IANA time zone", "The time zone isn't one RoadTrip knows."),
    # request bodies (app.models.trips, app.notify.models, app.location.models)
    (
        "That isn't a time zone RoadTrip knows",
        "That isn't a time zone RoadTrip knows. Use a name like America/Chicago.",
    ),
    ("The end date must be on or after the start date", "The end date must be on or after the start date."),
    ("Enter a valid email address", "Enter a valid email address."),
    (
        "Enter the phone number with its country code",
        "Enter the phone number with its country code, like +14155550100.",
    ),
    ("Use a 24-hour time like 22:00", "Use a 24-hour time like 22:00."),
    ("Location accuracy must be 100 km or less", "Location accuracy must be 100 km or less."),
)


def validator_sentence(message: str) -> str | None:
    """The sentence to show for a pydantic `value_error` / `assertion_error` message, or None when it isn't a known
    validator message (then say only which field is wrong: the message could echo the submitted value)."""
    message = message.removeprefix("Value error, ").removeprefix("Assertion failed, ")
    for start, sentence in VALIDATOR_SENTENCES:
        if message.startswith(start):
            return sentence
    return None
