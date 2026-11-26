"""Message contract shared by the command pipeline, scheduler, orchestrator and worker."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime
from typing import Any, Literal

from pydantic import BaseModel, Field

TaskKind = Literal[
    "trip.changed",  # itinerary version applied -> orchestrator builds fan-out DAG
    "agent.task",  # one node of a fan-out DAG or a scheduled agent run
    "location.update",  # member location crossed a threshold / geofence
    "schedule.tick",  # periodic adaptive-cadence evaluation
    "notify",  # deliver a notification out-of-band
]


class TaskMessage(BaseModel):
    id: str = Field(default_factory=lambda: str(uuid.uuid4()))
    kind: TaskKind
    tripId: str | None = None
    runId: str | None = None
    taskType: str | None = None  # e.g. routing, conditions, gonogo, explorer, logistics, bookings, people, briefing
    scope: dict[str, Any] = Field(default_factory=dict)  # e.g. {"stopIds": [...], "legIds": [...]}
    dependsOn: list[str] = Field(default_factory=list)
    version: int | None = None  # itinerary version this task was computed for
    attempt: int = 0
    createdAt: datetime = Field(default_factory=lambda: datetime.now(UTC))
