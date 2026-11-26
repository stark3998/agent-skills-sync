"""Realtime fan-out to clients. Memory implementation records events (tests); Web PubSub implementation lives in
`app.realtime.webpubsub` and is selected when REALTIME_MODE=webpubsub.

Events are published to the Web PubSub group `trip:{tripId}` as JSON: {"event": str, "data": {...}}.
Common events: itinerary.version, command.preview, fleet.progress, advisory.new, location.update, proposal.new.
"""

from __future__ import annotations

from typing import Any, Protocol


class RealtimePublisher(Protocol):
    async def publish(self, trip_id: str, event: str, data: dict[str, Any]) -> None: ...

    async def client_access(self, user_id: str, trip_ids: list[str]) -> dict[str, Any]:
        """Return {"url": <wss url with token>} allowing the client to join only these trip groups."""
        ...

    async def aclose(self) -> None: ...


class MemoryRealtime:
    def __init__(self) -> None:
        self.events: list[tuple[str, str, dict[str, Any]]] = []

    async def publish(self, trip_id: str, event: str, data: dict[str, Any]) -> None:
        self.events.append((trip_id, event, data))

    async def client_access(self, user_id: str, trip_ids: list[str]) -> dict[str, Any]:
        return {"url": None, "groups": [f"trip:{t}" for t in trip_ids]}

    async def aclose(self) -> None:
        return None
