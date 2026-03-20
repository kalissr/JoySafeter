"""Pydantic data models for the Assembler control plane."""

from __future__ import annotations

import time
import uuid
from enum import Enum
from typing import Any

from pydantic import BaseModel, Field


class Topic(str, Enum):
    GOAL_PLAN = "goal/plan"
    GRAPH_BUILD = "graph/build"
    GATE_CHECK = "gate/check"
    META_EVAL = "eval/meta"
    KERNEL_ADVISE = "kernel/advise"
    AGENT_ROUTE = "agent/route"
    SCHEDULE_TICK = "schedule/tick"
    DEBATE_TICK = "debate/tick"
    RESULT = "result"
    HEARTBEAT = "watchdog/heartbeat"


class Message(BaseModel):
    id: str = Field(default_factory=lambda: f"msg-{uuid.uuid4().hex[:12]}")
    topic: Topic
    from_agent: str = Field(default="system", alias="from")
    to_agent: str = Field(default="", alias="to")
    priority: int = 5
    payload: dict[str, Any] = Field(default_factory=dict)
    created_at: float = Field(default_factory=time.time)

    model_config = {"populate_by_name": True}


class GoalItem(BaseModel):
    id: str
    title: str
    score: float = 0.0
    status: str = "active"


class PlannedGoals(BaseModel):
    generated_at: str = ""
    runtime: str = "daemon"
    overall_score_input: float = 0.5
    items: list[GoalItem] = Field(default_factory=list)


class TaskNode(BaseModel):
    id: str
    title: str = ""
    status: str = "pending"
    goal_ids: list[str] = Field(default_factory=list)
    priority: float = 0.0
    agent: str = ""
    cooldown_until: str = ""
    quarantined: bool = False


class TaskGraph(BaseModel):
    generated_at: str = ""
    nodes: list[TaskNode] = Field(default_factory=list)


class DebateVerdict(str, Enum):
    APPROVE = "approve"
    FAST_APPROVE = "fast_approve"
    REVISE = "revise"
    REJECT = "reject"
    ESCALATE = "escalate"


class EvalResult(BaseModel):
    overall_score: float = 0.0
    modules: dict[str, float] = Field(default_factory=dict)


class ReleaseDecision(str, Enum):
    PROMOTE = "promote"
    HOLD = "hold"
    FREEZE = "freeze"


class AgentID(str, Enum):
    MAIN = "main"
    RECON = "recon"
    EXPLOIT = "exploit"
    EVOLUTION = "evolution"
    HEARTBEAT = "heartbeat"


class PayloadEntry(BaseModel):
    id: str
    kind: str = "learning"
    title: str = ""
    category: str = ""
    tags: list[str] = Field(default_factory=list)
    summary: str = ""
    steps: list[str] = Field(default_factory=list)
    commands: list[str] = Field(default_factory=list)
    references: list[str] = Field(default_factory=list)
