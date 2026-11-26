"""LLM access for every APP_NAME agent (Microsoft Foundry, Responses API).

Verified live (2026-11-22) against Foundry account `dapa` / project `dapa`, deployment `gpt-6.1-sol`:
  * base_url  = <FOUNDRY_PROJECT_ENDPOINT>/openai/v1/   (https://dapa.services.ai.azure.com/api/projects/dapa/openai/v1/)
  * auth      = Entra bearer token, scope https://ai.azure.com/.default (async token provider as `api_key`),
                or FOUNDRY_API_KEY (local only) on the same URL.
  * web search = Responses tool {"type": "web_search", "search_context_size": ..., "user_location": {...}}
                (Web IQ grounding; citations arrive as `url_citation` annotations on output_text parts).
  * structured output = text.format {type: json_schema, strict: true}; function tools with strict schemas.
  * gpt-6.1-sol is a reasoning model: `temperature` is rejected (400) -> dropped automatically; we run with
    store=False and include=["reasoning.encrypted_content"] so reasoning items can be replayed in the tool loop.

Use `get_llm(services)`; never construct the OpenAI SDK client elsewhere. Tests use `app.agents.fake.FakeLLM`
via `services.override("llm", FakeLLM(...))`.
"""

from __future__ import annotations

import asyncio
import email.utils
import json
import logging
import random
import re
import time
from collections.abc import AsyncIterator, Callable
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any, Literal, Protocol

from pydantic import BaseModel, ValidationError
from tenacity import AsyncRetrying, retry_if_exception, stop_after_attempt

from app.agents.guardrails import redact, with_preamble
from app.agents.tools import Tool, schema_name, strict_json_schema
from app.agents.usage import BudgetExceeded, check_budget, estimate_tokens, record_usage

if TYPE_CHECKING:  # pragma: no cover
    from app.agents.runtime import RunContext
    from app.services import Services

log = logging.getLogger(__name__)

FOUNDRY_SCOPE = "https://ai.azure.com/.default"
MAX_STEPS = 8

__all__ = [
    "LLM",
    "BudgetExceeded",
    "Citation",
    "FoundryLLM",
    "LLMError",
    "LLMOutputError",
    "LLMResult",
    "StreamEvent",
    "Usage",
    "cut_off_code",
    "get_llm",
]


# --- result types ----------------------------------------------------------------------------------------------


class LLMError(RuntimeError):
    """The model call failed in a non-retryable way (or retries were exhausted).

    `code` says why, so the HTTP layer can tell users the right thing (docs/api-errors.md): `ai_auth_failed`
    (credential/role/key), `ai_rate_limited` (with `retry_after`), `ai_timeout`, `ai_input_rejected` (content
    filter / bad request), `ai_output_invalid` (unusable output, e.g. a response cut off by the output cap before
    any answer; see `cut_off_code`) or `ai_unavailable` (anything else).
    """

    code = "ai_unavailable"

    def __init__(self, message: str = "", *, code: str | None = None, retry_after: float | None = None) -> None:
        super().__init__(message)
        if code is not None:
            self.code = code
        self.retry_after = retry_after


class LLMOutputError(LLMError):
    """The model's final output could not be parsed/validated against the requested schema (after one retry)."""

    code = "ai_output_invalid"


Citation = dict[str, str]  # {"title": ..., "url": ...}


@dataclass
class Usage:
    input_tokens: int = 0
    output_tokens: int = 0
    total: int = 0

    def add(self, input_tokens: int, output_tokens: int) -> None:
        self.input_tokens += int(input_tokens or 0)
        self.output_tokens += int(output_tokens or 0)
        self.total = self.input_tokens + self.output_tokens


@dataclass
class LLMResult:
    text: str = ""
    parsed: BaseModel | None = None
    citations: list[Citation] = field(default_factory=list)
    usage: Usage = field(default_factory=Usage)
    steps: list[dict[str, Any]] = field(default_factory=list)
    #: Why the final answer was cut short (`max_output_tokens`, `content_filter`, ...), or None when it completed.
    #: `text` is then only what arrived before the cut (possibly nothing, when earlier steps ran function tools): a
    #: fragment, never a complete answer. Callers that keep what the tools produced decide what the cut means.
    incomplete: str | None = None


def cut_off_code(reason: str | None) -> str:
    """`LLMError.code` for an answer cut off before anything usable: Azure's content filter refused it
    (`ai_input_rejected`), anything else (the output cap: reasoning tokens count against it) is `ai_output_invalid`."""
    return "ai_input_rejected" if reason == "content_filter" else "ai_output_invalid"


StreamEventType = Literal[
    "text_delta", "tool_call_started", "tool_call_finished", "citation", "reset", "done"
]


@dataclass
class StreamEvent:
    """Streaming event.

    text_delta: `text` is the delta. tool_call_started/finished: `data` = {name, call_id, ok?} plus, for a function
    tool, `args` (its parsed arguments, on started: it starts when it runs) and, for `web_search`, `action` (what the
    search did: `{type: search, query}` / `{type: open_page, url}` / ..., on finished).
    citation: `data` = {title, url}. reset: discard text so far (schema retry). done: `result` is the LLMResult.
    """

    type: StreamEventType
    text: str | None = None
    data: dict[str, Any] = field(default_factory=dict)
    result: LLMResult | None = None


class LLM(Protocol):
    async def generate(
        self,
        *,
        system: str,
        input: str | list[dict],
        schema: type[BaseModel] | None = None,
        tools: list[Tool] | None = None,
        web_search: bool = False,
        user_location: dict | None = None,
        max_output_tokens: int = 4000,
        run: RunContext | None = None,
        temperature: float | None = None,
        reasoning_effort: str | None = None,
    ) -> LLMResult: ...

    def stream(
        self,
        *,
        system: str,
        input: str | list[dict],
        schema: type[BaseModel] | None = None,
        tools: list[Tool] | None = None,
        web_search: bool = False,
        user_location: dict | None = None,
        max_output_tokens: int = 4000,
        run: RunContext | None = None,
        temperature: float | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[StreamEvent]: ...


# --- helpers ---------------------------------------------------------------------------------------------------


def _g(obj: Any, name: str, default: Any = None) -> Any:
    """Attribute-or-key access (SDK objects in prod, dicts in tests)."""
    if obj is None:
        return default
    if isinstance(obj, dict):
        return obj.get(name, default)
    return getattr(obj, name, default)


def _as_input_item(item: Any) -> dict:
    if isinstance(item, dict):
        return dict(item)
    dump = getattr(item, "model_dump", None)
    if dump is None:  # pragma: no cover - defensive
        raise TypeError(f"cannot replay output item {type(item)!r}")
    return dump(exclude_none=True, mode="json")


def _plain(value: Any) -> dict[str, Any]:
    """An SDK object (or dict) as a plain JSON dict; {} when there is none."""
    if value is None:
        return {}
    if isinstance(value, dict):
        return dict(value)
    dump = getattr(value, "model_dump", None)
    return dump(exclude_none=True, mode="json") if dump is not None else {}


def _normalize_input(value: str | list[dict]) -> list[dict]:
    if isinstance(value, str):
        return [{"role": "user", "content": value}]
    return [dict(v) for v in value]


def _web_search_tool(user_location: dict | None, context_size: str) -> dict:
    t: dict[str, Any] = {"type": "web_search", "search_context_size": context_size}
    if user_location:
        loc = {k: v for k, v in user_location.items() if v is not None}
        loc.setdefault("type", "approximate")
        t["user_location"] = loc
    return t


def _retry_after_s(exc: BaseException) -> float | None:
    resp = getattr(exc, "response", None)
    headers = getattr(resp, "headers", None)
    if not headers:
        return None
    ms = headers.get("retry-after-ms")
    if ms:
        try:
            return float(ms) / 1000.0
        except ValueError:
            pass
    ra = headers.get("retry-after")
    if not ra:
        return None
    try:
        return float(ra)
    except ValueError:
        try:
            dt = email.utils.parsedate_to_datetime(ra)
            return max(0.0, dt.timestamp() - time.time())
        except (TypeError, ValueError):
            return None


def _status_code(exc: BaseException) -> int | None:
    code = getattr(exc, "status_code", None)
    return code if isinstance(code, int) else None


def _llm_error_code(exc: BaseException) -> str:
    """`LLMError.code` for an `openai.APIError` that survived the retries."""
    import openai

    if isinstance(exc, openai.APITimeoutError):
        return "ai_timeout"
    if isinstance(exc, openai.APIConnectionError):
        return "ai_unavailable"
    code = _status_code(exc)
    if code in (401, 403):
        return "ai_auth_failed"
    if code == 429:
        return "ai_rate_limited"
    if code in (400, 413, 422):
        return "ai_input_rejected"
    return "ai_unavailable"


def _response_error_code(err: Any) -> str:
    """`LLMError.code` for a Responses API error object (a `response.failed` / `error` stream event, or a
    non-streamed response with status `failed`)."""
    code = str(_g(err, "code", "") or "").lower()
    if "rate_limit" in code:
        return "ai_rate_limited"
    if code in ("invalid_prompt", "content_filter") or "content_policy" in code:
        return "ai_input_rejected"
    if "timeout" in code:
        return "ai_timeout"
    return "ai_unavailable"


def _is_retryable(exc: BaseException) -> bool:
    import openai

    if isinstance(exc, openai.APIConnectionError):  # includes APITimeoutError
        return True
    code = _status_code(exc)
    return code is not None and (code in (408, 409, 429) or code >= 500)


_UNSUPPORTED_RE = re.compile(r"Unsupported (?:parameter|value): '([A-Za-z_.]+)'")


@dataclass
class _Call:
    name: str
    call_id: str
    arguments: str

    def parsed_args(self) -> dict[str, Any]:
        """The arguments as a dict ({} when they aren't a JSON object): for step details, never for running."""
        try:
            args = json.loads(self.arguments or "{}")
        except ValueError:
            return {}
        return args if isinstance(args, dict) else {}


# --- Foundry implementation ------------------------------------------------------------------------------------


class FoundryLLM:
    """Responses API client with a function-tool loop, structured outputs, budgets and retries."""

    def __init__(
        self,
        services: Services,
        *,
        client: Any | None = None,
        model: str | None = None,
        max_steps: int = MAX_STEPS,
        timeout_s: float = 120.0,
        max_attempts: int = 4,
        max_retry_wait_s: float = 30.0,
        tool_timeout_s: float = 60.0,
        max_tool_output_chars: int = 24_000,
        web_search_context_size: str = "medium",
        sleep: Callable[[float], Any] = asyncio.sleep,
    ) -> None:
        self.services = services
        self.settings = services.settings
        self.model = model or self.settings.foundry_model
        self.max_steps = max_steps
        self.timeout_s = timeout_s
        self.max_attempts = max_attempts
        self.max_retry_wait_s = max_retry_wait_s
        self.tool_timeout_s = tool_timeout_s
        self.max_tool_output_chars = max_tool_output_chars
        self.web_search_context_size = web_search_context_size
        self._sleep = sleep
        self._client = client
        self._owned_credential: Any | None = None
        self._unsupported: set[str] = set()

    @classmethod
    def from_services(cls, services: Services) -> FoundryLLM:
        return cls(services)

    # -- client ---------------------------------------------------------------------------------------------

    @property
    def base_url(self) -> str:
        return self.settings.foundry_project_endpoint.rstrip("/") + "/openai/v1/"

    def client(self) -> Any:
        if self._client is None:
            from openai import AsyncOpenAI

            api_key: Any
            if self.settings.foundry_api_key:
                api_key = self.settings.foundry_api_key
            else:
                from azure.identity.aio import get_bearer_token_provider

                api_key = get_bearer_token_provider(self._credential(), FOUNDRY_SCOPE)
            self._client = AsyncOpenAI(
                base_url=self.base_url, api_key=api_key, timeout=self.timeout_s, max_retries=0
            )
        return self._client

    def _credential(self) -> Any:
        if self.settings.azure_client_id or self.settings.is_azure:
            from app.core.azure import get_credential

            return get_credential(self.settings)  # user-assigned managed identity (shared, not owned)
        # Local dev: use `az login` / VS Code / env credentials. Managed identity is excluded because dev boxes and
        # build VMs may expose an unrelated IMDS identity that DefaultAzureCredential would otherwise pick first.
        from azure.identity.aio import DefaultAzureCredential

        self._owned_credential = DefaultAzureCredential(exclude_managed_identity_credential=True)
        return self._owned_credential

    async def aclose(self) -> None:
        if self._client is not None and hasattr(self._client, "close"):
            try:
                await self._client.close()
            except Exception:  # pragma: no cover - best effort
                log.debug("error closing openai client", exc_info=True)
        if self._owned_credential is not None:
            await self._owned_credential.close()
            self._owned_credential = None

    # -- raw call with retries ------------------------------------------------------------------------------

    def _wait(self, retry_state: Any) -> float:
        exc = retry_state.outcome.exception() if retry_state.outcome else None
        ra = _retry_after_s(exc) if exc else None
        if ra is not None:
            return min(ra, self.max_retry_wait_s)
        base = min(self.max_retry_wait_s, 1.0 * (2 ** (retry_state.attempt_number - 1)))
        return base * (0.5 + random.random() / 2)

    async def _create(self, params: dict[str, Any]) -> Any:
        import openai

        params = {k: v for k, v in params.items() if k not in self._unsupported}
        retrying = AsyncRetrying(
            stop=stop_after_attempt(self.max_attempts),
            wait=self._wait,
            retry=retry_if_exception(_is_retryable),
            sleep=self._sleep,
            reraise=True,
        )
        try:
            async for attempt in retrying:
                with attempt:
                    try:
                        return await self.client().responses.create(**params)
                    except openai.BadRequestError as e:
                        m = _UNSUPPORTED_RE.search(str(e))
                        key = m.group(1).split(".")[0] if m else None
                        if key and key in params and key not in ("model", "input", "tools", "text"):
                            log.info("model %s rejected parameter %r; retrying without it", self.model, key)
                            self._unsupported.add(key)
                            params = {k: v for k, v in params.items() if k != key}
                            return await self.client().responses.create(**params)
                        raise
        except openai.APIError as e:
            raise LLMError(
                redact(f"Foundry call failed: {type(e).__name__}: {e}")[:1000],
                code=_llm_error_code(e),
                retry_after=_retry_after_s(e),
            ) from e
        except openai.OpenAIError as e:
            # SDK-side configuration errors (e.g. no api_key) are not APIError.
            raise LLMError(redact(f"Foundry client error: {type(e).__name__}: {e}")[:1000]) from e
        except Exception as e:
            # The bearer-token provider runs before the SDK's own error mapping, so an expired `az login`
            # (ClientAuthenticationError / CredentialUnavailableError) or an unreachable AAD endpoint
            # (ServiceRequestError) arrives here raw. Anything else is a bug and propagates as before.
            from azure.core.exceptions import ClientAuthenticationError, ServiceRequestError

            if isinstance(e, ClientAuthenticationError):
                raise LLMError(
                    redact(f"Foundry credential failed: {type(e).__name__}: {e}")[:1000], code="ai_auth_failed"
                ) from e
            if isinstance(e, ServiceRequestError):
                raise LLMError(redact(f"Foundry credential unreachable: {type(e).__name__}: {e}")[:1000]) from e
            raise
        raise LLMError("unreachable")  # pragma: no cover

    # -- public API -----------------------------------------------------------------------------------------

    async def generate(
        self,
        *,
        system: str,
        input: str | list[dict],
        schema: type[BaseModel] | None = None,
        tools: list[Tool] | None = None,
        web_search: bool = False,
        user_location: dict | None = None,
        max_output_tokens: int = 4000,
        run: RunContext | None = None,
        temperature: float | None = None,
        reasoning_effort: str | None = None,
    ) -> LLMResult:
        result: LLMResult | None = None
        async for ev in self._loop(
            streaming=False,
            system=system,
            input=input,
            schema=schema,
            tools=tools,
            web_search=web_search,
            user_location=user_location,
            max_output_tokens=max_output_tokens,
            run=run,
            temperature=temperature,
            reasoning_effort=reasoning_effort,
        ):
            if ev.type == "done":
                result = ev.result
        assert result is not None
        return result

    async def stream(
        self,
        *,
        system: str,
        input: str | list[dict],
        schema: type[BaseModel] | None = None,
        tools: list[Tool] | None = None,
        web_search: bool = False,
        user_location: dict | None = None,
        max_output_tokens: int = 4000,
        run: RunContext | None = None,
        temperature: float | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[StreamEvent]:
        async for ev in self._loop(
            streaming=True,
            system=system,
            input=input,
            schema=schema,
            tools=tools,
            web_search=web_search,
            user_location=user_location,
            max_output_tokens=max_output_tokens,
            run=run,
            temperature=temperature,
            reasoning_effort=reasoning_effort,
        ):
            yield ev

    # -- the loop -------------------------------------------------------------------------------------------

    async def _loop(
        self,
        *,
        streaming: bool,
        system: str,
        input: str | list[dict],
        schema: type[BaseModel] | None,
        tools: list[Tool] | None,
        web_search: bool,
        user_location: dict | None,
        max_output_tokens: int,
        run: RunContext | None,
        temperature: float | None,
        reasoning_effort: str | None,
    ) -> AsyncIterator[StreamEvent]:
        tools = list(tools or [])
        by_name = {t.name: t for t in tools}
        if len(by_name) != len(tools):
            raise ValueError("duplicate tool names")
        items = _normalize_input(input)
        instructions = with_preamble(system)

        base: dict[str, Any] = {
            "model": self.model,
            "instructions": instructions,
            "max_output_tokens": max_output_tokens,
            "store": False,
            "include": ["reasoning.encrypted_content"],
        }
        tool_defs = [t.to_openai() for t in tools]
        if web_search:
            tool_defs.append(_web_search_tool(user_location, self.web_search_context_size))
        if tool_defs:
            base["tools"] = tool_defs
        if schema is not None:
            base["text"] = {
                "format": {
                    "type": "json_schema",
                    "name": schema_name(schema),
                    "schema": strict_json_schema(schema),
                    "strict": True,
                }
            }
        if temperature is not None:
            base["temperature"] = temperature
        if reasoning_effort:
            base["reasoning"] = {"effort": reasoning_effort}

        result = LLMResult()
        seen_urls: set[str] = set()
        schema_retried = False
        ran_tools = False  # an earlier step ran function tools (their effects may already be visible to the caller)

        for step in range(1, self.max_steps + 1):
            params = dict(base, input=items)
            if tool_defs and step == self.max_steps:
                params["tool_choice"] = "none"  # last step: force a final answer

            estimate = estimate_tokens(instructions, items, tool_defs, max_output_tokens=max_output_tokens)
            if run is not None:
                run.check_budget(estimate)
            await check_budget(self.services, estimate)

            t0 = time.monotonic()
            resp: Any = None
            if streaming:
                params["stream"] = True
                stream = await self._create(params)
                async for ev in self._events(stream):
                    etype = _g(ev, "type")
                    if etype == "response.output_text.delta":
                        yield StreamEvent("text_delta", text=_g(ev, "delta", ""))
                    elif etype == "response.output_item.added":
                        # A function tool starts when it runs (below), once its arguments are known.
                        it = _g(ev, "item")
                        if _g(it, "type") == "web_search_call":
                            yield StreamEvent(
                                "tool_call_started", data={"name": "web_search", "call_id": _g(it, "id")}
                            )
                    elif etype == "response.output_item.done":
                        it = _g(ev, "item")
                        if _g(it, "type") == "web_search_call":
                            yield StreamEvent(
                                "tool_call_finished",
                                data={
                                    "name": "web_search",
                                    "call_id": _g(it, "id"),
                                    "ok": _g(it, "status") == "completed",
                                    "action": _plain(_g(it, "action")),
                                },
                            )
                    elif etype == "response.output_text.annotation.added":
                        c = self._citation(_g(ev, "annotation"), seen_urls)
                        if c:
                            result.citations.append(c)
                            yield StreamEvent("citation", data=c)
                    elif etype in ("response.completed", "response.incomplete"):
                        resp = _g(ev, "response")
                    elif etype in ("response.failed", "error"):
                        err = _g(_g(ev, "response"), "error") or ev
                        detail = _g(err, "message") or _g(ev, "message") or etype
                        raise LLMError(
                            redact(f"Foundry stream failed: {detail}")[:1000], code=_response_error_code(err)
                        )
                if resp is None:
                    raise LLMError("Foundry stream ended without a final response")
            else:
                resp = await self._create(params)
                if _g(resp, "status") == "failed":
                    err = _g(resp, "error")
                    raise LLMError(
                        redact(f"Foundry response failed: {_g(err, 'message') or 'no details'}")[:1000],
                        code=_response_error_code(err),
                    )

            ms = int((time.monotonic() - t0) * 1000)
            usage = _g(resp, "usage")
            in_tok, out_tok = int(_g(usage, "input_tokens", 0) or 0), int(_g(usage, "output_tokens", 0) or 0)
            result.usage.add(in_tok, out_tok)
            if run is not None:
                run.add_usage(in_tok, out_tok)
            try:
                await record_usage(self.services, in_tok, out_tok, model=self.model)
            except Exception:  # accounting must never break the agent
                log.warning("failed to record LLM usage", exc_info=True)

            output = list(_g(resp, "output", []) or [])
            text_parts: list[str] = []
            refusal: str | None = None
            calls: list[_Call] = []
            web_searches = 0
            for it in output:
                itype = _g(it, "type")
                if itype == "message":
                    for part in _g(it, "content", []) or []:
                        ptype = _g(part, "type")
                        if ptype == "output_text":
                            text_parts.append(_g(part, "text", "") or "")
                            for ann in _g(part, "annotations", []) or []:
                                c = self._citation(ann, seen_urls)
                                if c:
                                    result.citations.append(c)
                                    if streaming:  # annotation events may not be emitted by every backend
                                        yield StreamEvent("citation", data=c)
                        elif ptype == "refusal":
                            refusal = _g(part, "refusal", "") or "refused"
                elif itype == "function_call":
                    calls.append(
                        _Call(_g(it, "name", ""), _g(it, "call_id", ""), _g(it, "arguments", "") or "{}")
                    )
                elif itype == "web_search_call":
                    web_searches += 1

            result.steps.append(
                {
                    "step": step,
                    "kind": "model",
                    "responseId": _g(resp, "id"),
                    "status": _g(resp, "status"),
                    "inputTokens": in_tok,
                    "outputTokens": out_tok,
                    "ms": ms,
                    "toolCalls": [c.name for c in calls],
                    "webSearches": web_searches,
                }
            )
            log.debug(
                "llm step=%d model=%s in=%d out=%d ms=%d tools=%s web=%d",
                step,
                self.model,
                in_tok,
                out_tok,
                ms,
                [c.name for c in calls],
                web_searches,
            )

            cut_off: str | None = None
            if _g(resp, "status") == "incomplete":
                # Cut short by the output cap (reasoning tokens count against it) or Azure's content filter. Text or
                # tool calls that did arrive are still used, and the result records the cut (`result.incomplete`).
                # With neither, it is a failure, never an empty answer (chat would show a blank reply, text->ops would
                # ask for a clarification nobody wrote), unless earlier steps already ran function tools: then what
                # they produced (a change card on screen, captured ops, a stored proposal) is the answer, and the
                # caller, which knows what that was, decides. A structured answer can't be empty, so it still fails.
                cut_off = str(_g(_g(resp, "incomplete_details"), "reason", "") or "unknown")
                if not calls and not "".join(text_parts).strip() and (schema is not None or not ran_tools):
                    raise LLMError(
                        f"Foundry response incomplete ({cut_off}) with no answer", code=cut_off_code(cut_off)
                    )
                kept = "the partial output" if calls or "".join(text_parts).strip() else "what the tools produced"
                log.info("llm step=%d incomplete (%s); using %s", step, cut_off, kept)

            if calls:
                ran_tools = True
                items.extend(_as_input_item(it) for it in output)
                if streaming:
                    for c in calls:
                        yield StreamEvent(
                            "tool_call_started", data={"name": c.name, "call_id": c.call_id, "args": c.parsed_args()}
                        )
                outputs = await asyncio.gather(*(self._run_tool(c, by_name, run, result) for c in calls))
                for c, (out_item, ok) in zip(calls, outputs, strict=True):
                    items.append(out_item)
                    if streaming:
                        yield StreamEvent(
                            "tool_call_finished", data={"name": c.name, "call_id": c.call_id, "ok": ok}
                        )
                continue

            text = "".join(text_parts).strip()
            if refusal is not None and not text:
                raise LLMOutputError(f"model refused: {refusal[:300]}")

            parsed: BaseModel | None = None
            if schema is not None:
                try:
                    parsed = schema.model_validate_json(text)
                except ValidationError as e:
                    if schema_retried or step >= self.max_steps:
                        raise LLMOutputError(
                            f"output failed {schema.__name__} validation after retry: {redact(str(e))[:500]}"
                        ) from e
                    schema_retried = True
                    items.extend(_as_input_item(it) for it in output)
                    items.append(
                        {
                            "role": "user",
                            "content": (
                                f"Your previous reply did not validate against the {schema_name(schema)} JSON schema:\n"
                                f"{str(e)[:2000]}\nReply again with ONLY a JSON object that satisfies the schema."
                            ),
                        }
                    )
                    result.steps.append({"step": step, "kind": "schema_retry", "errors": e.error_count()})
                    if streaming:
                        yield StreamEvent("reset")
                    continue

            result.text = text
            result.parsed = parsed
            result.incomplete = cut_off
            yield StreamEvent("done", result=result)
            return

        raise LLMError(f"tool loop exceeded {self.max_steps} steps", code="ai_output_invalid")

    async def _events(self, stream: Any) -> AsyncIterator[Any]:
        """Iterate a response stream, turning transport/SDK failures mid-stream into coded `LLMError`s (the SDK
        maps errors only for the initial request; a dropped or timed-out stream raises httpx/openai errors here)."""
        import httpx
        import openai

        it = stream.__aiter__()
        while True:
            try:
                ev = await it.__anext__()
            except StopAsyncIteration:
                return
            except openai.APIError as e:
                raise LLMError(
                    redact(f"Foundry stream failed: {type(e).__name__}: {e}")[:1000],
                    code=_llm_error_code(e),
                    retry_after=_retry_after_s(e),
                ) from e
            except httpx.TimeoutException as e:
                raise LLMError(f"Foundry stream timed out: {type(e).__name__}", code="ai_timeout") from e
            except httpx.HTTPError as e:
                raise LLMError(f"Foundry stream interrupted: {type(e).__name__}") from e
            yield ev

    # -- tools ----------------------------------------------------------------------------------------------

    @staticmethod
    def _citation(ann: Any, seen: set[str]) -> Citation | None:
        if _g(ann, "type") != "url_citation":
            return None
        url = _g(ann, "url")
        if not url or url in seen:
            return None
        seen.add(url)
        return {"title": _g(ann, "title") or url, "url": url}

    async def _run_tool(
        self, call: _Call, by_name: dict[str, Tool], run: RunContext | None, result: LLMResult
    ) -> tuple[dict, bool]:
        t0 = time.monotonic()
        ok = False
        err: str | None = None
        tool = by_name.get(call.name)
        out: Any
        if tool is None:
            out = {"error": f"unknown tool {call.name!r}"}
            err = "unknown tool"
        else:
            try:
                out = await asyncio.wait_for(tool.invoke(call.arguments, run), timeout=self.tool_timeout_s)
                ok = True
            except BudgetExceeded:
                raise
            except ValidationError as e:
                out = {
                    "error": "invalid arguments",
                    "details": e.errors(include_url=False, include_input=False),
                }
                err = "invalid arguments"
            except TimeoutError:
                out = {"error": "tool timed out"}
                err = "timeout"
            except Exception as e:
                log.warning("tool %s failed: %s", call.name, redact(f"{type(e).__name__}: {e}")[:300])
                out = {"error": f"tool failed ({type(e).__name__})"}
                err = type(e).__name__
        payload = json.dumps(out, default=str, ensure_ascii=False)
        if len(payload) > self.max_tool_output_chars:
            payload = json.dumps(
                {"truncated": True, "partial": payload[: self.max_tool_output_chars]}, ensure_ascii=False
            )
        step: dict[str, Any] = {
            "kind": "tool",
            "name": call.name,
            "callId": call.call_id,
            "ok": ok,
            "ms": int((time.monotonic() - t0) * 1000),
        }
        if err:
            step["error"] = err
        result.steps.append(step)
        return {"type": "function_call_output", "call_id": call.call_id, "output": payload}, ok


def get_llm(services: Services) -> LLM:
    """The process-wide LLM (lazily created; tests swap it with `services.override("llm", FakeLLM(...))`)."""
    return services.get_or_create("llm", FoundryLLM.from_services)
