"""Map known library / domain exceptions onto the API error contract (app/core/errors.py, docs/api-errors.md).

`to_api_error` is the single table used by the central handlers (app/api/errors.py) for exceptions that escape a
route, and by code that reports errors in-band (the chat SSE stream, text-to-ops previews) so both say the same thing.
Imports are lazy: this module is imported from low-level packages and must not create import cycles.
"""

from __future__ import annotations

from app.core import errors as E


def mapped_exception_types() -> tuple[type[BaseException], ...]:
    """Exception classes `to_api_error` understands (registered as specific handlers, so they never reach the 500
    catch-all)."""
    import httpx
    from azure.core.exceptions import AzureError

    from app.agents.llm import LLMError
    from app.agents.usage import BudgetExceeded
    from app.db.errors import StoreError
    from app.maps.google import MapsError
    from app.maps.resolve import LinkError

    types: list[type[BaseException]] = [
        LLMError, BudgetExceeded, StoreError, MapsError, LinkError, AzureError, httpx.HTTPError, httpx.InvalidURL,
    ]
    try:  # Authlib's OAuth client uses httpx2, whose errors are not httpx.HTTPError subclasses.
        import httpx2  # type: ignore[import-not-found]

        types += [httpx2.HTTPError, httpx2.InvalidURL]
    except Exception:  # pragma: no cover - optional dependency
        pass
    return tuple(types)


_ASSISTANT_ERRORS: dict[str, type[E.ApiError]] = {
    "ai_auth_failed": E.AssistantAuthFailed,
    "ai_rate_limited": E.AssistantRateLimited,
    "ai_timeout": E.AssistantTimeout,
    "ai_output_invalid": E.AssistantOutputInvalid,
    "ai_input_rejected": E.AssistantInputRejected,
}


def to_api_error(exc: BaseException) -> E.ApiError | None:
    """The contract error for `exc`, or None when it is not a known failure (a bug -> 500 `internal_error`)."""
    if isinstance(exc, E.ApiError):
        return exc

    from app.agents.llm import LLMError
    from app.agents.usage import BudgetExceeded

    if isinstance(exc, LLMError):
        cls = _ASSISTANT_ERRORS.get(getattr(exc, "code", ""), E.AssistantUnavailable)
        retry = getattr(exc, "retry_after", None)
        if cls is E.AssistantRateLimited:
            return cls(retry_after=retry or 30)
        if cls is E.AssistantUnavailable:
            return cls(retry_after=retry or 60)
        return cls()
    if isinstance(exc, BudgetExceeded):
        if exc.scope == "daily":
            return E.AssistantBudgetExceeded(retry_after=E.seconds_until_utc_midnight())
        return E.AssistantUnavailable(
            "That request needs more of the trip assistant than one request may use. Try a smaller change."
        )

    from app.db.errors import Conflict, NotFound, PreconditionFailed, StoreUnavailable

    if isinstance(exc, StoreUnavailable):
        # Cosmos sends its own back-off (x-ms-retry-after-ms) on 429s; app.db.cosmos carries it as retry_after.
        return E.StorageUnavailable(retry_after=getattr(exc, "retry_after", None) or 5)
    if isinstance(exc, NotFound):
        return E.NotFoundError()
    if isinstance(exc, (Conflict, PreconditionFailed)):
        return E.ConflictError()

    from app.maps.google import MapsError, MapsNotConfigured, QuotaGuardExceeded

    if isinstance(exc, MapsNotConfigured):
        return E.MapsNotConfiguredError()
    if isinstance(exc, QuotaGuardExceeded):
        return E.MapsQuotaExceeded(retry_after=E.seconds_until_utc_midnight())
    if isinstance(exc, MapsError):
        return E.MapsUnavailable(retry_after=30)

    from app.maps.resolve import LinkError, LinkExpansionError, UnsafeRedirect, UnsupportedLink

    if isinstance(exc, LinkExpansionError) and getattr(exc, "transient", False):
        return E.LinkExpansionFailed(retry_after=30)
    if isinstance(exc, (UnsupportedLink, UnsafeRedirect)):
        return E.UnsupportedLinkError()
    if isinstance(exc, LinkError):
        return E.UnresolvableLink()

    from azure.core.exceptions import AzureError

    if isinstance(exc, AzureError):
        # Cosmos/Blob/Queue/credential failures that weren't translated closer to the source.
        if type(exc).__module__.startswith(("azure.cosmos", "azure.storage")):
            return E.StorageUnavailable(retry_after=5)
        return E.ServiceUnavailable(retry_after=10)

    import httpx

    if isinstance(exc, (httpx.HTTPError, httpx.InvalidURL)) or type(exc).__module__.startswith("httpx2"):
        return E.UpstreamUnavailable(retry_after=30)
    return None
