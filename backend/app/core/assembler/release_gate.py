"""Release Gate — evaluates promotion readiness.

Port of tools/go/daemon/workers/release_gate.go to Python.
"""

from __future__ import annotations

import json
import logging
from pathlib import Path

from .models import ReleaseDecision

logger = logging.getLogger(__name__)


def evaluate_release(workspace: str) -> dict:
    """Check if the system is ready for promotion."""
    ws = Path(workspace)

    def _read(rel: str) -> dict:
        fp = ws / rel
        if fp.exists():
            try:
                return json.loads(fp.read_text(encoding="utf-8"))
            except Exception:
                pass
        return {}

    scoreboard = _read("memory/runtime/scoreboard.json")
    meta_sb = _read("memory/runtime/meta-scoreboard.json")
    health = _read("memory/runtime/control-plane-health.json")
    kernel = _read("memory/runtime/kernel-state.json")

    overall = scoreboard.get("latest", {}).get("overall_score", 0)
    meta_overall = meta_sb.get("overall_score", 0)
    health_ok = health.get("status") == "ok"
    experiment_window = kernel.get("experiment_window_open", False)

    reasons = []
    decision = ReleaseDecision.PROMOTE

    if overall < 0.7:
        decision = ReleaseDecision.HOLD
        reasons.append(f"overall_score {overall:.2f} < 0.7")

    if meta_overall < 0.6:
        decision = ReleaseDecision.HOLD
        reasons.append(f"meta_score {meta_overall:.2f} < 0.6")

    if not health_ok:
        decision = ReleaseDecision.FREEZE
        reasons.append("control plane unhealthy")

    if experiment_window:
        decision = ReleaseDecision.FREEZE
        reasons.append("experiment window open")

    result = {
        "decision": decision.value,
        "overall_score": overall,
        "meta_score": meta_overall,
        "health_ok": health_ok,
        "reasons": reasons,
    }

    out_path = ws / "memory/runtime/release-state.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")

    return result
