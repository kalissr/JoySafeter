"""Task Graph Builder — constructs a dependency-aware scheduling graph from goals.

Port of tools/go/daemon/workers/task_graph_builder.go to Python.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .models import TaskGraph, TaskNode

logger = logging.getLogger(__name__)


def _read_json(ws: Path, rel: str) -> Any:
    fp = ws / rel
    if fp.exists():
        try:
            return json.loads(fp.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            pass
    return {}


def _resolve_agent(task_id: str, goal_ids: list[str]) -> str:
    for gid in goal_ids:
        gl = gid.lower()
        if any(k in gl for k in ("recon", "asset", "domain")):
            return "recon"
        if any(k in gl for k in ("exploit", "vuln", "auth")):
            return "exploit"
        if any(k in gl for k in ("learn", "skill", "innov", "evolution")):
            return "evolution"
        if any(k in gl for k in ("verify", "audit", "eval", "release", "govern")):
            return "heartbeat"
    return "main"


def build_task_graph(workspace: str | Path) -> TaskGraph:
    ws = Path(workspace)
    registry = _read_json(ws, "memory/runtime/task-registry.json")
    planned = _read_json(ws, "memory/runtime/planned-goals.json")
    task_state = _read_json(ws, "memory/runtime/task-state.json")
    policy = _read_json(ws, "memory/runtime/decision-policy.json")

    active_goal_ids = {g["id"] for g in planned.get("items", []) if g.get("status") == "active"}
    quarantine_ids = set(policy.get("quarantine_tasks", []))
    deprioritize_ids = set(policy.get("deprioritize_tasks", []))
    states = task_state.get("tasks", {})

    now_str = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    nodes: list[TaskNode] = []

    for task in registry.get("tasks", []):
        tid = task.get("id", "")
        goal_ids = task.get("goal_ids", [])
        if not any(gid in active_goal_ids for gid in goal_ids):
            continue

        ts = states.get(tid, {})
        status = ts.get("status", "pending")
        cooldown = ts.get("cooldown_until", "")
        quarantined = tid in quarantine_ids

        base_pri = float(task.get("priority", 5))
        if tid in deprioritize_ids:
            base_pri *= 0.3

        failures = int(ts.get("consecutive_failures", 0))
        base_pri -= failures * 0.5

        agent = _resolve_agent(tid, goal_ids)

        if status in ("pending", "retry") and not quarantined and not cooldown:
            status = "eligible"

        nodes.append(TaskNode(
            id=tid,
            title=task.get("title", ""),
            status=status,
            goal_ids=goal_ids,
            priority=round(base_pri, 2),
            agent=agent,
            cooldown_until=cooldown,
            quarantined=quarantined,
        ))

    nodes.sort(key=lambda n: (-n.priority, n.id))

    graph = TaskGraph(generated_at=now_str, nodes=nodes)
    out_path = ws / "memory/runtime/task-graph.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(graph.model_dump_json(indent=2) + "\n", encoding="utf-8")
    return graph
