"""Agent run lifecycle: per-run token budget, `agent_run` status docs and `fleet.progress` realtime events.

    async with agent_run(services, trip_id, run_id, "conditions", scope={"legs": [...]}) as run:
        if not changed:
            run.mark_skipped("collector inputs unchanged")
        else:
            result = await llm.generate(system=..., input=..., schema=Out, run=run)
            run.summary = "2 advisories"

The `agent_run` doc lives in the trips container (pk `/tripId`):
    {id: "run_<runId>_<taskType>", tripId, type: "agent_run", runId, taskType, scope, status, startedAt,
     finishedAt, usage, summary, error, ttl: 14 days}
Exceptions raised inside the block are recorded on the doc (status=failed) and then re-raised.
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any, Literal

from app.agents.usage import BudgetExceeded
from app.models.base import utc_now

if TYPE_CHECKING:  # pragma: no cover
    from app.services import Services

log = logging.getLogger(__name__)

AGENT_RUN_TTL_S = 14 * 86400
RunStatus = Literal["running", "succeeded", "failed", "skipped"]


@dataclass
class RunContext:
    trip_id: str
    run_id: str
    task_type: str
    services: Services
    budget_tokens: int
    used_tokens: int = 0
    user_id: str | None = None
    input_tokens: int = 0
    output_tokens: int = 0
    llm_calls: int = 0
    summary: str | None = None
    skipped_reason: str | None = None
    extra: dict[str, Any] = field(default_factory=dict)

    @property
    def remaining_tokens(self) -> int:
        return max(self.budget_tokens - self.used_tokens, 0)

    def check_budget(self, estimate: int = 0) -> None:
        if self.used_tokens + max(estimate, 0) > self.budget_tokens:
            raise BudgetExceeded("run", self.used_tokens, estimate, self.budget_tokens)

    def add_usage(self, input_tokens: int, output_tokens: int) -> None:
        self.input_tokens += int(input_tokens)
        self.output_tokens += int(output_tokens)
        self.used_tokens += int(input_tokens) + int(output_tokens)
        self.llm_calls += 1

    def mark_skipped(self, reason: str) -> None:
        self.skipped_reason = reason

    def usage(self) -> dict[str, int]:
        return {
            "inputTokens": self.input_tokens,
            "outputTokens": self.output_tokens,
            "totalTokens": self.used_tokens,
            "llmCalls": self.llm_calls,
        }


def run_doc_id(run_id: str, task_type: str) -> str:
    return f"run_{run_id}_{task_type}"


async def _publish(services: Services, trip_id: str, data: dict[str, Any]) -> None:
    try:
        await services.realtime.publish(trip_id, "fleet.progress", data)
    except Exception:  # realtime is best-effort; never fail the agent because a socket push failed
        log.warning("fleet.progress publish failed for trip %s", trip_id, exc_info=True)


@asynccontextmanager
async def agent_run(
    services: Services,
    trip_id: str,
    run_id: str,
    task_type: str,
    scope: dict[str, Any] | None = None,
    *,
    user_id: str | None = None,
    budget_tokens: int | None = None,
) -> AsyncIterator[RunContext]:
    ctx = RunContext(
        trip_id=trip_id,
        run_id=run_id,
        task_type=task_type,
        services=services,
        budget_tokens=budget_tokens if budget_tokens is not None else services.settings.llm_run_token_cap,
        user_id=user_id,
    )
    started = utc_now()
    t0 = time.monotonic()
    doc: dict[str, Any] = {
        "id": run_doc_id(run_id, task_type),
        "tripId": trip_id,
        "type": "agent_run",
        "runId": run_id,
        "taskType": task_type,
        "scope": scope or {},
        "status": "running",
        "startedAt": started.isoformat(),
        "finishedAt": None,
        "usage": ctx.usage(),
        "summary": None,
        "error": None,
        "createdAt": started.isoformat(),
        "updatedAt": started.isoformat(),
        "ttl": AGENT_RUN_TTL_S,
    }
    existing = await services.store.trips.get(doc["id"], trip_id)
    if existing:  # re-delivery of the same task: keep the original creation time, count attempts
        doc["createdAt"] = existing.get("createdAt", doc["createdAt"])
        doc["attempt"] = int(existing.get("attempt", 1)) + 1
    else:
        doc["attempt"] = 1
    await services.store.trips.upsert(doc)
    await _publish(
        services,
        trip_id,
        {"runId": run_id, "taskType": task_type, "status": "running", "startedAt": doc["startedAt"]},
    )

    status: RunStatus = "succeeded"
    error: str | None = None
    error_code: str | None = None
    try:
        yield ctx
        if ctx.skipped_reason is not None:
            status = "skipped"
    except BaseException as exc:
        status = "failed"
        # The doc and the realtime payload get a stable code and a human summary; the raw exception (which can
        # carry credential-chain details, upstream payloads or ids) only goes to the server log.
        from app.jobs.errors import log_cause, task_error

        if isinstance(exc, (Exception, asyncio.CancelledError)):
            # The worker's per-task time limit cancels the handler, so a run it stops sees CancelledError:
            # `task_error` reports that as `timeout`, exactly like the fleet task.
            error_code, error = task_error(exc)
        else:  # KeyboardInterrupt / SystemExit: the process is going away
            error_code, error = "internal_error", "This step was stopped."
        log.warning("agent_run %s failed (%s): %s", run_id, error_code, log_cause(exc))
        raise
    finally:
        finished = utc_now()
        doc.update(
            status=status,
            finishedAt=finished.isoformat(),
            updatedAt=finished.isoformat(),
            durationMs=int((time.monotonic() - t0) * 1000),
            usage=ctx.usage(),
            summary=ctx.summary if status != "skipped" else (ctx.summary or ctx.skipped_reason),
            error=error,
            errorCode=error_code,
        )
        try:
            await services.store.trips.upsert(doc)
        except Exception:
            log.exception("failed to persist agent_run %s", doc["id"])
        payload = {
            "runId": run_id,
            "taskType": task_type,
            "status": status,
            "finishedAt": doc["finishedAt"],
            "summary": doc["summary"],
            "usage": doc["usage"],
        }
        if error:
            payload["error"] = error
            payload["errorCode"] = error_code
        await _publish(services, trip_id, payload)
