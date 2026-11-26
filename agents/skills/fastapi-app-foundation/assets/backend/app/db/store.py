"""Document store abstraction over Cosmos DB (NoSQL API) with an in-memory twin for local dev & tests.

Containers and partition keys:
  users  -> /id      (user profiles, refresh tokens, device tokens)
  trips  -> /tripId  (every trip-scoped doc, discriminated by `type`)
  cache  -> /key     (collector snapshots, resolved links, LLM input hashes)

Only equality / IN filters are supported by `list()` so both implementations behave identically.
Every write returns the stored doc including `_etag`; pass `if_match=<etag>` for optimistic concurrency.
"""

from __future__ import annotations

import copy
import re
import time
import uuid
from collections.abc import Iterable
from typing import Any, Protocol

from app.db.errors import Conflict, NotFound, PreconditionFailed

CONTAINERS: dict[str, str] = {"users": "id", "trips": "tripId", "cache": "key"}

_INVALID_ID_CHARS = re.compile(r"[/\\?#\x00-\x1f\x7f]")


def is_valid_id(value: object) -> bool:
    """An id / partition key Cosmos DB accepts: 1-255 characters, no `/ \\ ? #` and no control characters.

    Check untrusted ids (URL path parameters) before a point read: Cosmos answers such ids with 400/401 errors,
    which would otherwise surface as a server error or an outage instead of "not found".
    """
    return isinstance(value, str) and 0 < len(value) <= 255 and not _INVALID_ID_CHARS.search(value)


class Container(Protocol):
    name: str
    pk_field: str

    async def get(self, id: str, pk: str) -> dict | None: ...

    async def create(self, doc: dict) -> dict: ...

    async def upsert(self, doc: dict, *, if_match: str | None = None) -> dict: ...

    async def replace(self, doc: dict, *, if_match: str | None = None) -> dict: ...

    async def delete(self, id: str, pk: str, *, if_match: str | None = None) -> None: ...

    async def list(
        self,
        pk: str | None = None,
        *,
        where: dict[str, Any] | None = None,
        order_by: str | None = None,
        desc: bool = False,
        limit: int | None = None,
    ) -> list[dict]: ...


class DocumentStore(Protocol):
    users: Container
    trips: Container
    cache: Container

    async def aclose(self) -> None: ...


def _matches(doc: dict, where: dict[str, Any] | None) -> bool:
    if not where:
        return True
    for key, expected in where.items():
        actual = doc.get(key)
        if isinstance(expected, (list, tuple, set)):
            if actual not in expected:
                return False
        elif actual != expected:
            return False
    return True


class MemoryContainer:
    def __init__(self, name: str, pk_field: str) -> None:
        self.name = name
        self.pk_field = pk_field
        self._docs: dict[tuple[str, str], dict] = {}

    def _key(self, doc: dict) -> tuple[str, str]:
        if "id" not in doc:
            raise ValueError("document requires 'id'")
        if self.pk_field not in doc:
            raise ValueError(f"document requires partition key '{self.pk_field}'")
        return (str(doc[self.pk_field]), str(doc["id"]))

    def _stamp(self, doc: dict) -> dict:
        stored = copy.deepcopy(doc)
        stored["_etag"] = f'"{uuid.uuid4()}"'
        stored["_ts"] = int(time.time())
        return stored

    async def get(self, id: str, pk: str) -> dict | None:
        doc = self._docs.get((str(pk), str(id)))
        return copy.deepcopy(doc) if doc else None

    async def create(self, doc: dict) -> dict:
        key = self._key(doc)
        if key in self._docs:
            raise Conflict(f"{self.name}: {key} exists")
        self._docs[key] = self._stamp(doc)
        return copy.deepcopy(self._docs[key])

    async def upsert(self, doc: dict, *, if_match: str | None = None) -> dict:
        key = self._key(doc)
        existing = self._docs.get(key)
        if if_match is not None and (existing is None or existing["_etag"] != if_match):
            raise PreconditionFailed(f"{self.name}: etag mismatch for {key}")
        self._docs[key] = self._stamp(doc)
        return copy.deepcopy(self._docs[key])

    async def replace(self, doc: dict, *, if_match: str | None = None) -> dict:
        key = self._key(doc)
        existing = self._docs.get(key)
        if existing is None:
            raise NotFound(f"{self.name}: {key}")
        if if_match is not None and existing["_etag"] != if_match:
            raise PreconditionFailed(f"{self.name}: etag mismatch for {key}")
        self._docs[key] = self._stamp(doc)
        return copy.deepcopy(self._docs[key])

    async def delete(self, id: str, pk: str, *, if_match: str | None = None) -> None:
        key = (str(pk), str(id))
        existing = self._docs.get(key)
        if existing is None:
            raise NotFound(f"{self.name}: {key}")
        if if_match is not None and existing["_etag"] != if_match:
            raise PreconditionFailed(f"{self.name}: etag mismatch for {key}")
        del self._docs[key]

    async def list(
        self,
        pk: str | None = None,
        *,
        where: dict[str, Any] | None = None,
        order_by: str | None = None,
        desc: bool = False,
        limit: int | None = None,
    ) -> list[dict]:
        docs: Iterable[dict] = (
            d for (p, _), d in self._docs.items() if (pk is None or p == str(pk)) and _matches(d, where)
        )
        out = [copy.deepcopy(d) for d in docs]
        if order_by:
            out.sort(key=lambda d: (d.get(order_by) is None, d.get(order_by)), reverse=desc)
        return out[:limit] if limit else out


class MemoryStore:
    def __init__(self) -> None:
        self.users = MemoryContainer("users", CONTAINERS["users"])
        self.trips = MemoryContainer("trips", CONTAINERS["trips"])
        self.cache = MemoryContainer("cache", CONTAINERS["cache"])

    async def aclose(self) -> None:
        return None
