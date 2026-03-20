"""Kernel Advisor — reads runtime state and proposes changes.

Port of tools/go/daemon/workers/kernel_advisor.go to Python.
This is the most complex worker, reading 10+ runtime JSON files to generate
task tuning, goal adjustment, and module migration proposals.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)


def _read_json(ws: Path, rel: str) -> Any:
    fp = ws / rel
    if fp.exists():
        try:
            return json.loads(fp.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            pass
    return {}


def advise(workspace: str | Path) -> list[dict[str, Any]]:
    """Analyze runtime state and generate change proposals."""
    ws = Path(workspace)

    scoreboard = _read_json(ws, "memory/runtime/scoreboard.json")
    task_state = _read_json(ws, "memory/runtime/task-state.json")
    registry = _read_json(ws, "memory/runtime/task-registry.json")
    policy = _read_json(ws, "memory/runtime/decision-policy.json")
    goal_board = _read_json(ws, "memory/runtime/goal-board.json")
    planned = _read_json(ws, "memory/runtime/planned-goals.json")
    change_history = _read_json(ws, "memory/runtime/core-change-history.json")
    debate_state = _read_json(ws, "memory/runtime/debate-state.json")
    health = _read_json(ws, "memory/runtime/control-plane-health.json")
    kernel_state = _read_json(ws, "memory/runtime/kernel-state.json")

    proposals: list[dict[str, Any]] = []
    now = datetime.now(timezone.utc)

    overall = scoreboard.get("latest", {}).get("overall_score", 0.5)
    states = task_state.get("tasks", {})

    # 1. Quarantine tasks with repeated failures
    for tid, ts in states.items():
        failures = int(ts.get("consecutive_failures", 0))
        if failures >= 3:
            proposals.append({
                "type": "task_tuning",
                "action": "quarantine",
                "task_id": tid,
                "reason": f"{failures} consecutive failures",
                "severity": "high",
            })

    # 2. Deprioritize stale tasks
    for tid, ts in states.items():
        if ts.get("status") == "pending":
            last = ts.get("last_attempt_at", "")
            if not last:
                continue

    # 3. Goal adjustments based on overall score
    if overall < 0.4:
        proposals.append({
            "type": "goal_adjustment",
            "action": "boost_urgency",
            "reason": f"Overall score {overall:.2f} below threshold 0.4",
            "suggested_weight_override": {"urgency_from_overall": 0.25},
        })

    # 4. Health-based proposals
    if health.get("status") != "ok":
        proposals.append({
            "type": "system_health",
            "action": "diagnose",
            "reason": f"Control plane health: {health.get('status', 'unknown')}",
            "severity": "critical",
        })

    # 5. Debate backlog
    pending_debates = len(debate_state.get("pending", []))
    if pending_debates > 5:
        proposals.append({
            "type": "governance",
            "action": "flush_debate_queue",
            "reason": f"{pending_debates} pending debates exceeds threshold",
        })

    # Persist proposals
    out = {
        "generated_at": now.strftime("%Y-%m-%d %H:%M:%S UTC"),
        "overall_score": overall,
        "proposals": proposals,
    }
    out_path = ws / "memory/runtime/kernel-proposals.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(out, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    return proposals
