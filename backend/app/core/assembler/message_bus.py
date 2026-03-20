"""In-process async pub/sub message bus.

Port of tools/go/daemon/bus/bus.go to Python asyncio.
"""

from __future__ import annotations

import asyncio
import logging
from collections import defaultdict
from typing import Any

from .models import Message, Topic

logger = logging.getLogger(__name__)


class MessageBus:
    """Async pub/sub message bus backed by asyncio.Queue."""

    def __init__(self) -> None:
        self._subscribers: dict[Topic, list[asyncio.Queue[Message]]] = defaultdict(list)
        self._closed = False

    def subscribe(self, topic: Topic, maxsize: int = 64) -> asyncio.Queue[Message]:
        q: asyncio.Queue[Message] = asyncio.Queue(maxsize=maxsize)
        self._subscribers[topic].append(q)
        return q

    async def publish(self, msg: Message) -> None:
        if self._closed:
            return
        for q in self._subscribers.get(msg.topic, []):
            try:
                q.put_nowait(msg)
            except asyncio.QueueFull:
                logger.warning("Queue full for topic %s, dropping message %s", msg.topic, msg.id)

    async def publish_and_wait(self, msg: Message, timeout: float = 30.0) -> Message | None:
        reply_q: asyncio.Queue[Message] = asyncio.Queue(1)
        msg.payload["_reply_queue_id"] = id(reply_q)
        self._subscribers[Topic.RESULT].append(reply_q)
        await self.publish(msg)
        try:
            return await asyncio.wait_for(reply_q.get(), timeout=timeout)
        except asyncio.TimeoutError:
            logger.warning("Timeout waiting for reply to %s", msg.topic)
            return None
        finally:
            subs = self._subscribers.get(Topic.RESULT, [])
            if reply_q in subs:
                subs.remove(reply_q)

    def close(self) -> None:
        self._closed = True
        self._subscribers.clear()

    @staticmethod
    def new_message(topic: Topic, from_agent: str = "system", to_agent: str = "", payload: dict[str, Any] | None = None) -> Message:
        return Message(topic=topic, **{"from": from_agent, "to": to_agent}, payload=payload or {})
