"""Function tools for LLM agents.

A `Tool` couples a name, description, Pydantic args model and an async handler. Its JSON schema is generated in
OpenAI *strict* mode (every object has `additionalProperties: false`, every property is required, optional values
are expressed as `anyOf [..., {"type": "null"}]`), so the model's arguments always validate against `args_model`.

    class EtaArgs(BaseModel):
        origin: str
        dest: str
        avoid_tolls: bool | None = None

    @tool(description="Drive time in hours between two places")
    async def get_eta(args: EtaArgs, ctx: RunContext | None) -> dict:
        return {"hours": 1.7}

`strict_json_schema(Model)` is also used for structured outputs (`text.format = json_schema, strict=true`).
"""

from __future__ import annotations

import copy
import inspect
import re
import typing
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any

from pydantic import BaseModel

if TYPE_CHECKING:  # pragma: no cover
    from app.agents.runtime import RunContext

ToolHandler = Callable[[Any, "RunContext | None"], Awaitable[Any]]

_NAME_RE = re.compile(r"^[a-zA-Z0-9_-]{1,64}$")
# Keywords that add tokens but no constraint value for the model.
_DROP_KEYS = {"title", "default", "examples", "discriminator"}


class StrictSchemaError(ValueError):
    """The model cannot be expressed in OpenAI strict JSON-schema mode (e.g. free-form dict fields)."""


def _resolve_ref(ref: str, root: dict) -> dict:
    if not ref.startswith("#/"):
        raise StrictSchemaError(f"unsupported $ref {ref!r}")
    node: Any = root
    for part in ref[2:].split("/"):
        node = node[part]
    return node


def _strictify(node: Any, root: dict, path: str, strict: bool) -> Any:
    if isinstance(node, list):
        return [_strictify(n, root, f"{path}[{i}]", strict) for i, n in enumerate(node)]
    if not isinstance(node, dict):
        return node

    node = {k: v for k, v in node.items() if k not in _DROP_KEYS}

    # $ref with sibling keywords (e.g. description) is not allowed in strict mode -> inline the target.
    if "$ref" in node and len(node) > 1:
        target = copy.deepcopy(_resolve_ref(node.pop("$ref"), root))
        target.update(node)
        node = {k: v for k, v in target.items() if k not in _DROP_KEYS}

    # Pydantic emits oneOf for discriminated unions; strict mode supports anyOf only.
    if "oneOf" in node:
        node["anyOf"] = node.pop("oneOf")
    # Single-element allOf is how pydantic wraps refs with metadata.
    if "allOf" in node and len(node["allOf"]) == 1:
        inner = node.pop("allOf")[0]
        merged = dict(inner)
        merged.update(node)
        node = merged

    if node.get("type") == "object" or "properties" in node:
        props = node.get("properties", {})
        addl = node.get("additionalProperties")
        if strict and not props and addl not in (None, False):
            raise StrictSchemaError(
                f"{path or '<root>'}: free-form objects/dicts are not allowed in strict mode; "
                "model them as a list of key/value items or use Tool(strict=False)"
            )
        node["type"] = "object"
        node["properties"] = {k: _strictify(v, root, f"{path}.{k}", strict) for k, v in props.items()}
        if strict:
            node["additionalProperties"] = False
            node["required"] = list(node["properties"].keys())

    for key in ("items", "anyOf", "allOf", "prefixItems"):
        if key in node:
            node[key] = _strictify(node[key], root, f"{path}.{key}", strict)
    if "$defs" in node:
        node["$defs"] = {k: _strictify(v, root, f"$defs.{k}", strict) for k, v in node["$defs"].items()}
    return node


def strict_json_schema(model: type[BaseModel], *, strict: bool = True) -> dict:
    """JSON schema for `model` compatible with OpenAI strict function calling / structured outputs."""
    raw = model.model_json_schema(mode="validation")
    return _strictify(copy.deepcopy(raw), raw, "", strict)


def schema_name(model: type[BaseModel]) -> str:
    name = re.sub(r"[^a-zA-Z0-9_-]", "_", model.__name__)[:64]
    return name or "output"


@dataclass(frozen=True)
class Tool:
    name: str
    description: str
    args_model: type[BaseModel]
    handler: ToolHandler
    strict: bool = True

    def __post_init__(self) -> None:
        if not _NAME_RE.match(self.name):
            raise ValueError(f"invalid tool name {self.name!r}")
        # Fail fast at definition time rather than at the first model call.
        self.parameters_schema()

    def parameters_schema(self) -> dict:
        return strict_json_schema(self.args_model, strict=self.strict)

    def to_openai(self) -> dict:
        """Responses API function-tool definition."""
        return {
            "type": "function",
            "name": self.name,
            "description": self.description,
            "parameters": self.parameters_schema(),
            "strict": self.strict,
        }

    def parse_args(self, arguments: str | dict) -> BaseModel:
        if isinstance(arguments, str):
            return self.args_model.model_validate_json(arguments or "{}")
        return self.args_model.model_validate(arguments)

    async def invoke(self, arguments: str | dict, ctx: RunContext | None) -> Any:
        """Validate args and call the handler. Returns a JSON-serialisable value (BaseModels are dumped)."""
        args = self.parse_args(arguments)
        result = self.handler(args, ctx)
        if inspect.isawaitable(result):
            result = await result
        return to_jsonable(result)


def to_jsonable(value: Any) -> Any:
    if isinstance(value, BaseModel):
        return value.model_dump(mode="json")
    if isinstance(value, list | tuple):
        return [to_jsonable(v) for v in value]
    if isinstance(value, dict):
        return {k: to_jsonable(v) for k, v in value.items()}
    return value


def _args_model_from_handler(fn: Callable) -> type[BaseModel]:
    hints = typing.get_type_hints(fn)
    params = list(inspect.signature(fn).parameters)
    if not params:
        raise TypeError(f"tool handler {fn.__name__} must accept (args: <BaseModel>, ctx)")
    model = hints.get(params[0])
    if not (isinstance(model, type) and issubclass(model, BaseModel)):
        raise TypeError(f"first parameter of {fn.__name__} must be annotated with a pydantic BaseModel")
    return model


def tool(
    fn: Callable | None = None,
    *,
    name: str | None = None,
    description: str | None = None,
    strict: bool = True,
) -> Any:
    """Decorator turning `async def handler(args: ArgsModel, ctx) -> json` into a `Tool`.

    Usable bare (`@tool`) or with options (`@tool(name=..., description=...)`). The description defaults to the
    handler docstring.
    """

    def wrap(f: Callable) -> Tool:
        desc = description or inspect.getdoc(f) or ""
        if not desc:
            raise ValueError(f"tool {f.__name__} needs a description or docstring")
        return Tool(
            name=name or f.__name__,
            description=desc,
            args_model=_args_model_from_handler(f),
            handler=f,
            strict=strict,
        )

    return wrap(fn) if fn is not None else wrap
