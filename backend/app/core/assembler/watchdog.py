"""Watchdog — monitors worker heartbeats and restarts unresponsive ones.

Port of tools/go/daemon/watchdog/watchdog.go to Python.
"""

from __future__ import annotations

import asyncio
import logging
import time
from typing import Callable

logger = logging.getLogger(__name__)


class Watchdog:
    """Monitor worker heartbeats; restart if timeout exceeded."""

    def __init__(
        self,
        heartbeat_timeout: float = 90.0,
        check_interval: float = 30.0,
    ) -> None:
        self.heartbeat_timeout = heartbeat_timeout
        self.check_interval = check_interval
        self._last_heartbeat: dict[str, float] = {}
        self._restart_callbacks: dict[str, Callable] = {}
        self._running = False

    def register(self, worker_name: str, restart_fn: Callable) -> None:
        self._restart_callbacks[worker_name] = restart_fn
        self._last_heartbeat[worker_name] = time.time()

    def heartbeat(self, worker_name: str) -> None:
        self._last_heartbeat[worker_name] = time.time()

    async def run(self) -> None:
        self._running = True
        while self._running:
            await asyncio.sleep(self.check_interval)
            self._check()

    def _check(self) -> None:
        now = time.time()
        for name, last in self._last_heartbeat.items():
            elapsed = now - last
            if elapsed > self.heartbeat_timeout:
                logger.warning("[watchdog] %s unresponsive (%.0fs), restarting", name, elapsed)
                cb = self._restart_callbacks.get(name)
                if cb:
                    try:
                        cb()
                        self._last_heartbeat[name] = now
                    except Exception as e:
                        logger.error("[watchdog] restart %s failed: %s", name, e)

    def stop(self) -> None:
        self._running = False
