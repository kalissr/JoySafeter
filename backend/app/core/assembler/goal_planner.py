"""Goal Planner — scores and prioritizes goals based on weighted criteria.

Port of tools/go/daemon/workers/goal_planner.go to Python.
"""

from __future__ import annotations

import json
import logging
import math
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .models import GoalItem, PlannedGoals

logger = logging.getLogger(__name__)

DEFAULT_WEIGHTS = {
    "impact": 0.35,
    "confidence": 0.20,
    "reversibility": 0.15,
    "urgency_from_overall": 0.15,
    "expected_value": 0.15,
}


def _read_json(ws: Path, rel: str) -> Any:
    fp = ws / rel
    if fp.exists():
        try:
            return json.loads(fp.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            pass
    return {}


def compute_goals(workspace: str | Path) -> PlannedGoals:
    ws = Path(workspace)
    goal_board = _read_json(ws, "memory/runtime/goal-board.json")
    scoreboard = _read_json(ws, "memory/runtime/scoreboard.json")
    policy = _read_json(ws, "memory/runtime/decision-policy.json")
    registry = _read_json(ws, "memory/runtime/task-registry.json")
    task_state = _read_json(ws, "memory/runtime/task-state.json")

    weights = policy.get("scoring_weights", DEFAULT_WEIGHTS)
    goal_adj = policy.get("goal_adjustments", {})
    overall = scoreboard.get("latest", {}).get("overall_score", 0.5)

    w_impact = weights.get("impact", 0.35)
    w_conf = weights.get("confidence", 0.20)
    w_rev = weights.get("reversibility", 0.15)
    w_urg = weights.get("urgency_from_overall", 0.15)
    w_exp = weights.get("expected_value", 0.15)

    tasks = registry.get("tasks", [])
    states = task_state.get("tasks", {})

    planned: list[GoalItem] = []
    for goal in goal_board.get("goals", []):
        if goal.get("status") != "active":
            continue

        gid = goal.get("id", "")
        title = goal.get("title", "")
        impact = float(goal.get("impact", 0))
        conf = float(goal.get("confidence", 0))
        rev = float(goal.get("reversibility", 0))
        cost = max(float(goal.get("cost", 1)), 1)
        risk = max(float(goal.get("risk", 1)), 1)

        exp_val = 0.0
        failures = 0
        cnt = 0
        for task in tasks:
            if gid in (task.get("goal_ids") or []):
                cnt += 1
                exp_val += float(task.get("expected_value", 0))
                tid = task.get("id", "")
                ts = states.get(tid, {})
                failures += int(ts.get("consecutive_failures", 0))

        cnt = max(cnt, 1)
        exp_val = round(exp_val / cnt, 4)

        base = (
            impact * w_impact
            + conf * w_conf
            + rev * w_rev
            + (1 - overall) * 10 * w_urg
            + exp_val * 10 * w_exp
        )
        penalty = cost * 0.4 + risk * 0.6 + failures * 0.05
        adj = float(goal_adj.get(gid, 0))
        score = round(base - penalty + adj, 3)

        planned.append(GoalItem(id=gid, title=title, score=score, status="active"))

    planned.sort(key=lambda g: (-g.score, g.id))

    result = PlannedGoals(
        generated_at=datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
        overall_score_input=overall,
        items=planned,
    )

    out_path = ws / "memory/runtime/planned-goals.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(result.model_dump_json(indent=2) + "\n", encoding="utf-8")
    return result
