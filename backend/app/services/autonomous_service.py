"""Autonomous Service — manages the self-healing control loop lifecycle."""

from __future__ import annotations

import asyncio
import logging
from typing import Any

from app.core.assembler.message_bus import MessageBus
from app.core.assembler.scheduler import Scheduler
from app.core.assembler.watchdog import Watchdog

logger = logging.getLogger(__name__)


class AutonomousService:
    """Manage the autonomous control loop (scheduler + watchdog)."""

    def __init__(self, workspace: str = "/workspace") -> None:
        self.workspace = workspace
        self.bus = MessageBus()
        self.scheduler = Scheduler(workspace, self.bus)
        self.watchdog = Watchdog()
        self._task: asyncio.Task | None = None
        self._running = False

    async def start(self) -> dict[str, str]:
        if self._running:
            return {"status": "already_running"}

        self._running = True
        loop = asyncio.get_event_loop()
        self._task = loop.create_task(self._run())
        return {"status": "started"}

    async def _run(self) -> None:
        await asyncio.gather(
            self.scheduler.run(),
            self.watchdog.run(),
        )

    async def stop(self) -> dict[str, str]:
        self._running = False
        self.scheduler.stop()
        self.watchdog.stop()
        if self._task:
            self._task.cancel()
            self._task = None
        return {"status": "stopped"}

    def status(self) -> dict[str, Any]:
        return {
            "running": self._running,
            "ticks": self.scheduler._ticks if self.scheduler else 0,
        }
