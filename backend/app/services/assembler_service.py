"""Assembler Service — orchestrates the autonomous pentest control plane."""

from __future__ import annotations

import logging
from pathlib import Path
from typing import Any

from app.core.assembler.goal_planner import compute_goals
from app.core.assembler.task_graph_builder import build_task_graph
from app.core.assembler.kernel_advisor import advise
from app.core.assembler.meta_eval import compute_meta_eval
from app.core.assembler.release_gate import evaluate_release
from app.core.assembler.debate_coordinator import run_debate_cycle

logger = logging.getLogger(__name__)


class AssemblerService:
    """Main service orchestrating Assembler's autonomous control plane."""

    def __init__(self, workspace: str = "/workspace") -> None:
        self.workspace = workspace

    def plan_goals(self) -> dict[str, Any]:
        result = compute_goals(self.workspace)
        return result.model_dump()

    def build_graph(self) -> dict[str, Any]:
        result = build_task_graph(self.workspace)
        return result.model_dump()

    def get_kernel_advice(self) -> list[dict[str, Any]]:
        return advise(self.workspace)

    def evaluate(self) -> dict[str, Any]:
        result = compute_meta_eval(self.workspace)
        return result.model_dump()

    def check_release(self) -> dict[str, Any]:
        return evaluate_release(self.workspace)

    def run_debate(self) -> dict[str, Any]:
        return run_debate_cycle(self.workspace)

    def full_cycle(self) -> dict[str, Any]:
        """Execute one full autonomous cycle: plan → graph → advise → eval."""
        goals = self.plan_goals()
        graph = self.build_graph()
        advice = self.get_kernel_advice()
        evaluation = self.evaluate()
        release = self.check_release()
        return {
            "goals": goals,
            "graph": graph,
            "advice": advice,
            "evaluation": evaluation,
            "release": release,
        }
