"""Scriptable fake LLM for tests of other modules (no network).

    fake = FakeLLM([
        FakeTurn(tool_calls=[("get_eta", {"origin": "Denver", "dest": "Vail"})], result=Plan(hours=1.7)),
        "plain text reply",
    ])
    services.override("llm", fake)
    ...
    assert fake.calls[0].schema is Plan
    assert fake.calls[0].tool_outputs[0]["output"] == {"hours": 1.7}

Each `generate()`/`stream()` call pops one scripted item; alternatively pass `handler=callable(system, input, schema,
tools)` (sync or async). Scripted items / handler return values may be:
  * `LLMResult` — returned as-is (parsed is filled from text if a schema was given and parsed is None)
  * `str` — text (parsed via schema if one is given)
  * `BaseModel` instance — parsed result (text = its JSON)
  * `dict` — validated with the schema if given, else returned as JSON text
  * `FakeTurn` — invokes the requested tools (really calling their handlers) and then resolves `result`, which may
    itself be a callable receiving the list of tool outputs
  * an `Exception` instance — raised (e.g. `BudgetExceeded`, `LLMError`)
"""

from __future__ import annotations

import inspect
import json
from collections import deque
from collections.abc import AsyncIterator, Callable, Iterable
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any

from pydantic import BaseModel

from app.agents.llm import LLMResult, StreamEvent, Usage
from app.agents.tools import Tool

if TYPE_CHECKING:  # pragma: no cover
    from app.agents.runtime import RunContext


@dataclass
class FakeTurn:
    tool_calls: list[tuple[str, dict]] = field(default_factory=list)
    result: Any = ""
    citations: list[dict] = field(default_factory=list)
    usage: tuple[int, int] = (0, 0)


@dataclass
class FakeCall:
    system: str
    input: str | list[dict]
    schema: type[BaseModel] | None
    tools: list[Tool]
    web_search: bool
    user_location: dict | None
    max_output_tokens: int
    run: RunContext | None
    temperature: float | None
    reasoning_effort: str | None
    streamed: bool = False
    tool_outputs: list[dict] = field(default_factory=list)
    result: LLMResult | None = None

    @property
    def tool_names(self) -> list[str]:
        return [t.name for t in self.tools]

    @property
    def input_text(self) -> str:
        if isinstance(self.input, str):
            return self.input
        return json.dumps(self.input, default=str)


class FakeLLM:
    def __init__(
        self,
        responses: Iterable[Any] | None = None,
        *,
        handler: Callable[..., Any] | None = None,
        default: Any = None,
    ) -> None:
        self.queue: deque[Any] = deque(responses or [])
        self.handler = handler
        self.default = default
        self.calls: list[FakeCall] = []

    def push(self, *items: Any) -> FakeLLM:
        self.queue.extend(items)
        return self

    async def aclose(self) -> None:
        return None

    async def _next(self, call: FakeCall) -> Any:
        if self.queue:
            return self.queue.popleft()
        if self.handler is not None:
            out = self.handler(call.system, call.input, call.schema, call.tools)
            return await out if inspect.isawaitable(out) else out
        if self.default is not None:
            return self.default
        raise AssertionError(f"FakeLLM: no scripted response for call #{len(self.calls)}")

    @staticmethod
    def _to_result(item: Any, schema: type[BaseModel] | None) -> LLMResult:
        if isinstance(item, LLMResult):
            if schema is not None and item.parsed is None and item.text:
                item.parsed = schema.model_validate_json(item.text)
            return item
        if isinstance(item, BaseModel):
            return LLMResult(text=item.model_dump_json(), parsed=item)
        if isinstance(item, dict):
            if schema is not None:
                parsed = schema.model_validate(item)
                return LLMResult(text=parsed.model_dump_json(), parsed=parsed)
            return LLMResult(text=json.dumps(item, default=str))
        if isinstance(item, str):
            return LLMResult(
                text=item, parsed=schema.model_validate_json(item) if schema is not None else None
            )
        if item is None:
            return LLMResult()
        raise TypeError(f"FakeLLM cannot convert {type(item)!r} to LLMResult")

    async def _resolve(self, call: FakeCall) -> LLMResult:
        item = await self._next(call)
        if isinstance(item, BaseException):
            raise item
        steps: list[dict] = []
        usage = Usage()
        citations: list[dict] = []
        if isinstance(item, FakeTurn):
            by_name = {t.name: t for t in call.tools}
            for i, (name, args) in enumerate(item.tool_calls):
                if name not in by_name:
                    raise AssertionError(
                        f"FakeLLM: scripted tool {name!r} not offered (have {list(by_name)})"
                    )
                output = await by_name[name].invoke(args, call.run)
                call.tool_outputs.append(
                    {"name": name, "call_id": f"fake_call_{i}", "args": args, "output": output}
                )
                steps.append({"kind": "tool", "name": name, "callId": f"fake_call_{i}", "ok": True, "ms": 0})
            usage.add(*item.usage)
            citations = list(item.citations)
            final = item.result
            if callable(final) and not isinstance(final, type):
                final = final(call.tool_outputs)
                if inspect.isawaitable(final):
                    final = await final
            item = final
        result = self._to_result(item, call.schema)
        result.steps = steps + list(result.steps)
        if citations:
            result.citations = citations + [c for c in result.citations if c not in citations]
        if usage.total:
            result.usage = usage
        if call.run is not None and result.usage.total:
            call.run.add_usage(result.usage.input_tokens, result.usage.output_tokens)
        call.result = result
        return result

    def _record(self, streamed: bool, **kw: Any) -> FakeCall:
        call = FakeCall(tools=list(kw.pop("tools") or []), streamed=streamed, **kw)
        self.calls.append(call)
        return call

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
        call = self._record(
            False,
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
        )
        return await self._resolve(call)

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
        call = self._record(
            True,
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
        )
        result = await self._resolve(call)
        for out in call.tool_outputs:
            yield StreamEvent(
                "tool_call_started", data={"name": out["name"], "call_id": out["call_id"], "args": out["args"]}
            )
            yield StreamEvent(
                "tool_call_finished", data={"name": out["name"], "call_id": out["call_id"], "ok": True}
            )
        words = result.text.split(" ") if result.text else []
        for i, w in enumerate(words):
            yield StreamEvent("text_delta", text=w if i == 0 else " " + w)
        for c in result.citations:
            yield StreamEvent("citation", data=c)
        yield StreamEvent("done", result=result)
