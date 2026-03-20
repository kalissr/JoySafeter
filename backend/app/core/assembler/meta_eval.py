"""Meta Evaluation — synthesizes system health from multiple signals.

Port of tools/go/daemon/workers/meta_eval.go to Python.
"""

from __future__ import annotations

import json
import logging
import subprocess
from pathlib import Path

from .models import EvalResult

logger = logging.getLogger(__name__)


def compute_meta_eval(workspace: str) -> EvalResult:
    """Run meta-eval.sh and parse results, or compute from runtime state."""
    ws = Path(workspace)
    script = ws / "scripts" / "meta-eval.sh"

    if script.exists():
        try:
            proc = subprocess.run(
                ["bash", str(script)],
                cwd=str(ws),
                capture_output=True,
                text=True,
                timeout=120,
            )
            if proc.returncode == 0:
                data = json.loads(proc.stdout.strip().split("\n")[-1])
                return EvalResult(
                    overall_score=float(data.get("overall_score", 0)),
                    modules={k: float(v) for k, v in data.items() if k != "overall_score"},
                )
        except Exception as e:
            logger.warning("[meta-eval] script error: %s", e)

    scoreboard_path = ws / "memory/runtime/scoreboard.json"
    if scoreboard_path.exists():
        try:
            sb = json.loads(scoreboard_path.read_text(encoding="utf-8"))
            latest = sb.get("latest", {})
            return EvalResult(
                overall_score=float(latest.get("overall_score", 0)),
                modules={k: float(v) for k, v in latest.items() if k != "overall_score" and isinstance(v, (int, float))},
            )
        except Exception:
            pass

    return EvalResult()
