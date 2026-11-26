"""Service container shared by the web app and background jobs.

Core services are explicit fields. Subsystems (llm, notifier, maps, blobs, ...) register lazily with
`services.get_or_create("name", factory)` so independent modules never have to edit this file.
"""

from __future__ import annotations

import inspect
import logging
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

import httpx
from fastapi import Request

from app.config import Settings
from app.core.queue import MemoryQueue, TaskQueue
from app.core.realtime import MemoryRealtime, RealtimePublisher
from app.db.store import DocumentStore, MemoryStore

log = logging.getLogger(__name__)


@dataclass
class Services:
    settings: Settings
    store: DocumentStore
    queue: TaskQueue
    realtime: RealtimePublisher
    http: httpx.AsyncClient
    _registry: dict[str, Any] = field(default_factory=dict)

    def get_or_create(self, name: str, factory: Callable[[Services], Any]) -> Any:
        if name not in self._registry:
            self._registry[name] = factory(self)
        return self._registry[name]

    def override(self, name: str, value: Any) -> None:
        """Test hook: replace a lazily-registered subsystem (e.g. a fake LLM)."""
        self._registry[name] = value

    async def aclose(self) -> None:
        for name, svc in list(self._registry.items()):
            close = getattr(svc, "aclose", None)
            if close:
                try:
                    res = close()
                    if inspect.isawaitable(res):
                        await res
                except Exception:  # pragma: no cover - best effort shutdown
                    log.exception("error closing %s", name)
        await self.http.aclose()
        await self.queue.aclose()
        await self.realtime.aclose()
        await self.store.aclose()


def build_services(settings: Settings) -> Services:
    if settings.storage_mode == "cosmos":
        from app.db.cosmos import CosmosStore

        store: DocumentStore = CosmosStore(settings)
    else:
        store = MemoryStore()

    if settings.queue_mode == "azure":
        from app.core.queue import AzureStorageQueue

        queue: TaskQueue = AzureStorageQueue(settings)
    else:
        queue = MemoryQueue()

    if settings.realtime_mode == "webpubsub":
        from app.realtime.webpubsub import WebPubSubRealtime  # implemented by the realtime module

        realtime: RealtimePublisher = WebPubSubRealtime(settings)
    else:
        realtime = MemoryRealtime()

    http = httpx.AsyncClient(
        timeout=httpx.Timeout(20.0, connect=5.0),
        headers={"User-Agent": settings.nws_user_agent},
        follow_redirects=False,
    )
    return Services(settings=settings, store=store, queue=queue, realtime=realtime, http=http)


def get_services(request: Request) -> Services:
    return request.app.state.services
