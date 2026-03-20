"""Debate Coordinator — orchestrates adversarial deliberation pipeline.

Port of tools/go/daemon/workers/debate_coordinator.go to Python.
"""

from __future__ import annotations

import logging
import subprocess
from pathlib import Path

logger = logging.getLogger(__name__)

DEBATE_SCRIPTS = [
    "debate-open.sh",
    "debate-collect.sh",
    "debate-rebuttal.sh",
    "debate-judge.sh",
]


def run_debate_cycle(workspace: str) -> dict:
    """Execute the full debate pipeline: open → collect → rebuttal → judge."""
    ws = Path(workspace)
    scripts_dir = ws / "scripts"
    results = {}

    for script in DEBATE_SCRIPTS:
        script_path = scripts_dir / script
        if not script_path.exists():
            logger.warning("[debate] script missing: %s", script)
            results[script] = "missing"
            continue

        try:
            proc = subprocess.run(
                ["bash", str(script_path)],
                cwd=str(ws),
                capture_output=True,
                text=True,
                timeout=60,
            )
            results[script] = "ok" if proc.returncode == 0 else f"exit={proc.returncode}"
        except subprocess.TimeoutExpired:
            results[script] = "timeout"
        except Exception as e:
            results[script] = f"error: {e}"

    return results
