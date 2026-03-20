"""Agent Broker — routes messages between agents in the multi-agent topology.

Port of tools/go/daemon/broker/broker.go to Python.
"""

from __future__ import annotations

import json
import logging
from pathlib import Path
from typing import Any

from .models import AgentID, Message, Topic

logger = logging.getLogger(__name__)

AGENT_IDS = {a.value for a in AgentID}


def resolve_agent(task_id: str, goal_ids: list[str]) -> str:
    for gid in goal_ids:
        gl = gid.lower()
        if any(k in gl for k in ("recon", "asset", "domain")):
            return AgentID.RECON.value
        if any(k in gl for k in ("exploit", "vuln", "auth")):
            return AgentID.EXPLOIT.value
        if any(k in gl for k in ("learn", "skill", "innov", "evolution")):
            return AgentID.EVOLUTION.value
        if any(k in gl for k in ("verify", "audit", "eval", "release", "govern")):
            return AgentID.HEARTBEAT.value
    return AgentID.MAIN.value


class AgentBroker:
    """Routes messages between agents, with filesystem inbox fallback."""

    def __init__(self, workspace: str) -> None:
        self.workspace = Path(workspace)
        self._inbox_dir = self.workspace / "message-bus" / "inbox"
        self._outbox_dir = self.workspace / "message-bus" / "outbox"
        self._inbox_dir.mkdir(parents=True, exist_ok=True)
        self._outbox_dir.mkdir(parents=True, exist_ok=True)

    def dispatch(self, msg: Message) -> None:
        """Write message to filesystem inbox for the target agent."""
        target = msg.payload.get("to", msg.to_agent)
        if target not in AGENT_IDS:
            target = resolve_agent(msg.id, msg.payload.get("goal_ids", []))

        inbox_file = self._inbox_dir / f"{msg.id}.json"
        data = {
            "id": msg.id,
            "topic": msg.topic.value if hasattr(msg.topic, "value") else str(msg.topic),
            "from": msg.from_agent,
            "to": target,
            "priority": msg.priority,
            "payload": msg.payload,
            "created_at": msg.created_at,
        }
        inbox_file.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        logger.info("[broker] dispatched %s → %s", msg.id, target)

    def drain_inbox(self, agent_id: str, max_items: int = 10) -> list[dict[str, Any]]:
        """Read and remove messages from an agent's inbox."""
        items: list[dict[str, Any]] = []
        for f in sorted(self._inbox_dir.glob("*.json"))[:max_items]:
            try:
                data = json.loads(f.read_text(encoding="utf-8"))
                if data.get("to") == agent_id:
                    items.append(data)
                    f.rename(self._outbox_dir / f.name)
            except (json.JSONDecodeError, OSError):
                continue
        return items
