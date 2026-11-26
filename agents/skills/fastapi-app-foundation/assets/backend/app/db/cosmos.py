"""Cosmos DB implementation of the DocumentStore protocol (azure-cosmos async SDK).

Every SDK failure leaves this module as an `app.db.errors` exception, so routes and jobs never see Azure types and
an outage can never pass for "not found" or "conflict":

- 404 for the item: `get` returns None; `replace` / `delete` raise NotFound; a conditional `upsert`
  (`if_match=`) raises PreconditionFailed, like MemoryStore (the doc it meant to update is gone)
- 409 -> Conflict; 412 -> PreconditionFailed
- throttling (429), timeouts (408), 410/449, 5xx, a refused key / RBAC role / firewall (401, 403), a missing
  database or container (404 on create/list, or a 404 with a sub-status), network and credential errors ->
  CosmosUnavailable, a StoreUnavailable (503 `storage_unavailable`) whose `retry_after` (seconds or None) carries
  Cosmos' 429 back-off hint.
- any other 4xx (malformed query, document too large) is a bug on our side -> StoreError (500 `internal_error`)

Messages hold only the container, operation, status / sub-status, activity id and exception type (for the logs);
clients get fixed sentences from the central handlers.
"""

from __future__ import annotations

import math
from typing import Any

from azure.core import MatchConditions
from azure.core.exceptions import AzureError
from azure.cosmos import exceptions as cex
from azure.cosmos.aio import CosmosClient

from app.config import Settings
from app.core.azure import get_credential
from app.db.errors import Conflict, NotFound, PreconditionFailed, StoreError, StoreUnavailable
from app.db.store import CONTAINERS

_SYSTEM_KEYS = ("_rid", "_self", "_attachments")


def _clean(doc: dict) -> dict:
    for k in _SYSTEM_KEYS:
        doc.pop(k, None)
    return doc


def _etag_kwargs(if_match: str | None) -> dict:
    if if_match is None:
        return {}
    return {"etag": if_match, "match_condition": MatchConditions.IfNotModified}


#: 4xx answers that mean "not now" (credentials, permissions, throttling, timeouts), not "bad request".
_UNAVAILABLE_4XX = frozenset({401, 403, 408, 410, 429, 449})


def _item_missing(exc: AzureError) -> bool:
    """A plain 404 for the item itself (a sub-status means the database/container is missing or a session/
    partition problem, which is an outage, not a missing document)."""
    return isinstance(exc, cex.CosmosHttpResponseError) and exc.status_code == 404 and not exc.sub_status


def _retry_after(exc: cex.CosmosHttpResponseError) -> float | None:
    """Cosmos' 429 back-off hint (`x-ms-retry-after-ms`) in seconds (at least 1), if any."""
    raw = (exc.headers or {}).get("x-ms-retry-after-ms")
    try:
        seconds = float(raw) / 1000 if raw is not None else math.nan
    except (TypeError, ValueError):
        return None
    return max(1.0, seconds) if math.isfinite(seconds) else None


class CosmosUnavailable(StoreUnavailable):
    """Cosmos is throttling, unreachable or refusing our credential (503 `storage_unavailable`)."""

    def __init__(self, message: str, *, retry_after: float | None = None) -> None:
        super().__init__(message)
        self.retry_after = retry_after


class CosmosContainer:
    def __init__(self, client: Any, name: str, pk_field: str) -> None:
        self._c = client
        self.name = name
        self.pk_field = pk_field

    def _error(self, op: str, exc: AzureError, *, missing: type[StoreError] | None = None) -> StoreError:
        """Translate an SDK failure (see the module docstring). `missing` is what a plain 404 means for `op`;
        None means the container itself is missing (unavailable)."""
        where = f"{self.name}.{op}"
        if not isinstance(exc, cex.CosmosHttpResponseError):  # network, timeout or credential failure
            first_line = (str(exc).strip().splitlines() or [""])[0][:200]
            return CosmosUnavailable(f"{where}: {type(exc).__name__}: {first_line}")
        status, sub = exc.status_code, exc.sub_status
        activity = (exc.headers or {}).get("x-ms-activity-id")
        info = (
            f"{where}: Cosmos {status}"
            + (f"/{sub}" if sub else "")
            + (f" activity={activity}" if activity else "")
        )
        if _item_missing(exc) and missing is not None:
            return missing(info)
        if status == 409:
            return Conflict(info)
        if status == 412:
            return PreconditionFailed(info)
        if status and 400 <= status < 500 and status != 404 and status not in _UNAVAILABLE_4XX:
            return StoreError(f"{info} (request rejected)")  # e.g. 400 bad query, 413 document too large
        return CosmosUnavailable(info, retry_after=_retry_after(exc) if status == 429 else None)

    async def get(self, id: str, pk: str) -> dict | None:
        try:
            return _clean(await self._c.read_item(item=id, partition_key=pk))
        except AzureError as e:
            if _item_missing(e):
                return None
            raise self._error("get", e) from e

    async def create(self, doc: dict) -> dict:
        try:
            return _clean(await self._c.create_item(body=doc))
        except AzureError as e:
            raise self._error("create", e) from e

    async def upsert(self, doc: dict, *, if_match: str | None = None) -> dict:
        try:
            return _clean(await self._c.upsert_item(body=doc, **_etag_kwargs(if_match)))
        except AzureError as e:
            missing = PreconditionFailed if if_match is not None else None  # the doc to update is gone
            raise self._error("upsert", e, missing=missing) from e

    async def replace(self, doc: dict, *, if_match: str | None = None) -> dict:
        try:
            return _clean(await self._c.replace_item(item=doc["id"], body=doc, **_etag_kwargs(if_match)))
        except AzureError as e:
            raise self._error("replace", e, missing=NotFound) from e

    async def delete(self, id: str, pk: str, *, if_match: str | None = None) -> None:
        try:
            await self._c.delete_item(item=id, partition_key=pk, **_etag_kwargs(if_match))
        except AzureError as e:
            raise self._error("delete", e, missing=NotFound) from e

    async def list(
        self,
        pk: str | None = None,
        *,
        where: dict[str, Any] | None = None,
        order_by: str | None = None,
        desc: bool = False,
        limit: int | None = None,
    ) -> list[dict]:
        clauses: list[str] = []
        params: list[dict] = []
        for i, (key, value) in enumerate((where or {}).items()):
            name = f"@p{i}"
            if isinstance(value, (list, tuple, set)):
                clauses.append(f"ARRAY_CONTAINS({name}, c[\"{key}\"])")
                params.append({"name": name, "value": list(value)})
            else:
                clauses.append(f"c[\"{key}\"] = {name}")
                params.append({"name": name, "value": value})
        top = f"TOP {int(limit)} " if limit else ""
        sql = f"SELECT {top}* FROM c"
        if clauses:
            sql += " WHERE " + " AND ".join(clauses)
        if order_by:
            sql += f" ORDER BY c[\"{order_by}\"] {'DESC' if desc else 'ASC'}"
        kwargs: dict[str, Any] = {"query": sql, "parameters": params}
        if pk is not None:
            kwargs["partition_key"] = pk
        try:  # the query runs (and fails) while iterating, so the whole comprehension is guarded
            return [_clean(d) async for d in self._c.query_items(**kwargs)]
        except AzureError as e:
            raise self._error("list", e) from e


class CosmosStore:
    def __init__(self, settings: Settings) -> None:
        if not settings.cosmos_endpoint:
            raise RuntimeError("COSMOS_ENDPOINT is required when STORAGE_MODE=cosmos")
        credential = settings.cosmos_key or get_credential(settings)
        self._client = CosmosClient(settings.cosmos_endpoint, credential=credential)
        db = self._client.get_database_client(settings.cosmos_database)
        self.users = CosmosContainer(db.get_container_client("users"), "users", CONTAINERS["users"])
        self.trips = CosmosContainer(db.get_container_client("trips"), "trips", CONTAINERS["trips"])
        self.cache = CosmosContainer(db.get_container_client("cache"), "cache", CONTAINERS["cache"])

    async def aclose(self) -> None:
        await self._client.close()
