"""LLM token accounting and input-hash skipping, stored in the `cache` container (pk `/key`).

Daily usage doc (one per UTC day, OCC-updated):
    {id: "llm:usage:2026-11-22", key: same, type: "llm_usage", date, inputTokens, outputTokens, totalTokens, calls,
     byModel: {...}, ttl}

Input-hash doc (lets agents skip LLM calls when collector inputs are unchanged):
    {id: "llm:hash:<key>", key: same, type: "llm_input_hash", digest, ranAt, expiresAt, ttl}

    run_it, digest = await should_run(services, f"conditions:{trip_id}", collector_payload)
    if run_it:
        ... call the LLM ...
        await mark_ran(services, f"conditions:{trip_id}", digest, ttl_s=6 * 3600)
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import random
import re
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING, Any

from pydantic import BaseModel

from app.db.errors import Conflict, PreconditionFailed

if TYPE_CHECKING:  # pragma: no cover
    from app.services import Services

log = logging.getLogger(__name__)

USAGE_TTL_S = 45 * 86400
_OCC_ATTEMPTS = 10


class BudgetExceeded(RuntimeError):
    """Raised before an LLM call that would exceed the daily or per-run token cap."""

    def __init__(self, scope: str, used: int, estimate: int, cap: int) -> None:
        self.scope = scope
        self.used = used
        self.estimate = estimate
        self.cap = cap
        super().__init__(f"LLM {scope} token budget exceeded: used={used} + estimate={estimate} > cap={cap}")


def _now() -> datetime:
    return datetime.now(UTC)


def usage_key(day: datetime | str | None = None) -> str:
    if day is None:
        day = _now()
    if isinstance(day, datetime):
        day = day.astimezone(UTC).strftime("%Y-%m-%d")
    return f"llm:usage:{day}"


_DATA_URL = re.compile(r"data:[\w/+.-]+;base64,[A-Za-z0-9+/=]+")
# Binary attachments are billed by image tiles / extracted pages, not base64 length.
_TOKENS_PER_ATTACHMENT = 3000


def estimate_tokens(*parts: Any, max_output_tokens: int = 0) -> int:
    """Cheap upper-ish estimate (~4 chars/token) used for pre-flight budget checks."""
    chars = 0
    attachments = 0
    for p in parts:
        if p is None:
            continue
        text = p if isinstance(p, str) else json.dumps(p, default=str)
        text, n = _DATA_URL.subn("", text)
        attachments += n
        chars += len(text)
    return chars // 4 + attachments * _TOKENS_PER_ATTACHMENT + max_output_tokens


async def get_usage(services: Services, day: datetime | str | None = None) -> dict:
    key = usage_key(day)
    doc = await services.store.cache.get(key, key)
    return doc or {"id": key, "key": key, "inputTokens": 0, "outputTokens": 0, "totalTokens": 0, "calls": 0}


async def check_budget(services: Services, estimate: int) -> None:
    cap = services.settings.llm_daily_token_cap
    used = int((await get_usage(services)).get("totalTokens", 0))
    if used + max(estimate, 0) > cap:
        raise BudgetExceeded("daily", used, estimate, cap)


async def _occ_sleep(attempt: int) -> None:
    await asyncio.sleep(min(0.5, 0.01 * (2**attempt)) * random.random())


async def record_usage(
    services: Services, input_tokens: int, output_tokens: int, *, model: str | None = None
) -> dict:
    """Atomically add tokens to today's usage doc (create-or-OCC-replace with retries)."""
    key = usage_key()
    total = int(input_tokens) + int(output_tokens)
    for attempt in range(_OCC_ATTEMPTS):
        doc = await services.store.cache.get(key, key)
        try:
            if doc is None:
                fresh = {
                    "id": key,
                    "key": key,
                    "type": "llm_usage",
                    "date": key.rsplit(":", 1)[-1],
                    "inputTokens": int(input_tokens),
                    "outputTokens": int(output_tokens),
                    "totalTokens": total,
                    "calls": 1,
                    "byModel": {model: total} if model else {},
                    "updatedAt": _now().isoformat(),
                    "ttl": USAGE_TTL_S,
                }
                return await services.store.cache.create(fresh)
            etag = doc.pop("_etag", None)
            doc.pop("_ts", None)
            doc["inputTokens"] = int(doc.get("inputTokens", 0)) + int(input_tokens)
            doc["outputTokens"] = int(doc.get("outputTokens", 0)) + int(output_tokens)
            doc["totalTokens"] = int(doc.get("totalTokens", 0)) + total
            doc["calls"] = int(doc.get("calls", 0)) + 1
            if model:
                by_model = dict(doc.get("byModel") or {})
                by_model[model] = int(by_model.get(model, 0)) + total
                doc["byModel"] = by_model
            doc["updatedAt"] = _now().isoformat()
            return await services.store.cache.upsert(doc, if_match=etag)
        except (Conflict, PreconditionFailed):
            await _occ_sleep(attempt)
    log.warning("llm usage OCC retries exhausted for %s; usage not recorded (%d tokens)", key, total)
    return {}


# --- input-hash skip helpers -----------------------------------------------------------------------------------


def _canonical(payload: Any) -> str:
    if isinstance(payload, BaseModel):
        payload = payload.model_dump(mode="json")
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), default=str, ensure_ascii=False)


def digest_of(payload: Any) -> str:
    return hashlib.sha256(_canonical(payload).encode("utf-8")).hexdigest()


def _hash_doc_id(key: str) -> str:
    # Cosmos ids may not contain / \ ? # ; keep them readable but safe.
    return "llm:hash:" + re.sub(r"[/\\?#]", "_", key)[:200]


async def should_run(services: Services, key: str, payload: Any) -> tuple[bool, str]:
    """Return (True, digest) unless the same payload digest was marked as run and hasn't expired."""
    digest = digest_of(payload)
    doc_id = _hash_doc_id(key)
    doc = await services.store.cache.get(doc_id, doc_id)
    if not doc or doc.get("digest") != digest:
        return True, digest
    expires = doc.get("expiresAt")
    if expires:
        try:
            if datetime.fromisoformat(expires) <= _now():
                return True, digest
        except ValueError:
            return True, digest
    return False, digest


async def mark_ran(services: Services, key: str, digest: str, ttl_s: int) -> None:
    doc_id = _hash_doc_id(key)
    now = _now()
    await services.store.cache.upsert(
        {
            "id": doc_id,
            "key": doc_id,
            "type": "llm_input_hash",
            "digest": digest,
            "ranAt": now.isoformat(),
            "expiresAt": (now + timedelta(seconds=ttl_s)).isoformat(),
            "ttl": int(ttl_s),
        }
    )
