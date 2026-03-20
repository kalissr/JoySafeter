"""Scheduler — periodic tick publisher that triggers workers.

Port of tools/go/daemon/scheduler/scheduler.go to Python asyncio.
"""

from __future__ import annotations

import asyncio
import logging
from typing import TYPE_CHECKING

from .models import Message, Topic

if TYPE_CHECKING:
    from .message_bus import MessageBus

logger = logging.getLogger(__name__)


class Scheduler:
    """Fires typed bus messages on a timer (default every 120s)."""

    def __init__(self, workspace: str, bus: MessageBus, tick_interval: float = 120.0, kernel_tick_every: int = 4) -> None:
        self.workspace = workspace
        self.bus = bus
        self.tick_interval = tick_interval
        self.kernel_tick_every = kernel_tick_every
        self._ticks = 0
        self._running = False

    async def run(self) -> None:
        self._running = True
        await self._tick()
        while self._running:
            await asyncio.sleep(self.tick_interval)
            if self._running:
                await self._tick()

    async def _tick(self) -> None:
        self._ticks += 1
        logger.info("[scheduler] tick #%d", self._ticks)

        base_payload = {"tick": self._ticks}

        for topic in (Topic.GOAL_PLAN, Topic.GRAPH_BUILD, Topic.DEBATE_TICK):
            await self.bus.publish(Message(
                topic=topic,
                **{"from": "scheduler"},
                payload=base_payload,
            ))

        if self._ticks % self.kernel_tick_every == 0 or self._ticks == 1:
            for topic in (Topic.META_EVAL, Topic.KERNEL_ADVISE, Topic.GATE_CHECK):
                await self.bus.publish(Message(
                    topic=topic,
                    **{"from": "scheduler"},
                    payload=base_payload,
                ))

    def stop(self) -> None:
        self._running = False
