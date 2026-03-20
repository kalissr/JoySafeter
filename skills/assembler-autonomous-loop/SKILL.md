---
name: assembler-autonomous-loop
description: Self-healing autonomous control plane — goal planning, task graph construction, kernel advisory, change execution with sandbox isolation, and health monitoring.
---

# Assembler Autonomous Loop

## Purpose
Self-governing control plane that plans goals, builds task graphs, advises on kernel changes, executes changes in sandboxes, and monitors system health.

## Prerequisites
- Runtime state files (task-registry.json, scoreboard.json, etc.)
- Shell execution environment

## Core Workflow
1. **Goal Planning**: Score and prioritize goals (impact/confidence/urgency).
2. **Task Graph**: Build dependency graph from goals.
3. **Kernel Advisory**: Analyze state and propose changes.
4. **Change Execution**: Execute in sandbox, promote on success.
5. **Health Check**: Daily system health monitoring.
6. **Self-Repair**: Diagnose and fix failures automatically.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Control plane workflows
