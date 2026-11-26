"""Task queue abstraction: in-memory for dev/tests, Azure Storage Queue in Azure (KEDA scales the worker job)."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from typing import Any, Protocol

from app.config import Settings
from app.core.tasks import TaskMessage


@dataclass
class QueuedMessage:
    task: TaskMessage
    receipt: Any = None


class TaskQueue(Protocol):
    async def send(self, task: TaskMessage, *, delay_seconds: int = 0) -> None: ...

    async def receive(self, max_messages: int = 16, visibility_timeout: int = 300) -> list[QueuedMessage]: ...

    async def complete(self, msg: QueuedMessage) -> None: ...

    async def aclose(self) -> None: ...


class MemoryQueue:
    def __init__(self) -> None:
        self.items: list[TaskMessage] = []
        self._lock = asyncio.Lock()

    async def send(self, task: TaskMessage, *, delay_seconds: int = 0) -> None:
        async with self._lock:
            self.items.append(task)

    async def receive(self, max_messages: int = 16, visibility_timeout: int = 300) -> list[QueuedMessage]:
        async with self._lock:
            batch, self.items = self.items[:max_messages], self.items[max_messages:]
        return [QueuedMessage(task=t) for t in batch]

    async def complete(self, msg: QueuedMessage) -> None:
        return None

    async def aclose(self) -> None:
        return None


class AzureStorageQueue:
    def __init__(self, settings: Settings) -> None:
        from azure.storage.queue.aio import QueueClient

        if settings.storage_connection_string:
            self._client = QueueClient.from_connection_string(
                settings.storage_connection_string, settings.queue_name
            )
        else:
            from app.core.azure import get_credential

            if not settings.storage_account_url:
                raise RuntimeError("STORAGE_ACCOUNT_URL is required when QUEUE_MODE=azure")
            account = settings.storage_account_url.replace(".blob.", ".queue.")
            self._client = QueueClient(account, settings.queue_name, credential=get_credential(settings))

    async def send(self, task: TaskMessage, *, delay_seconds: int = 0) -> None:
        await self._client.send_message(task.model_dump_json(), visibility_timeout=delay_seconds or None)

    async def receive(self, max_messages: int = 16, visibility_timeout: int = 300) -> list[QueuedMessage]:
        out: list[QueuedMessage] = []
        async for m in self._client.receive_messages(
            messages_per_page=max_messages, visibility_timeout=visibility_timeout, max_messages=max_messages
        ):
            out.append(QueuedMessage(task=TaskMessage.model_validate_json(m.content), receipt=m))
        return out

    async def complete(self, msg: QueuedMessage) -> None:
        if msg.receipt is not None:
            await self._client.delete_message(msg.receipt)

    async def aclose(self) -> None:
        await self._client.close()
