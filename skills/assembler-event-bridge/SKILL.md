---
name: assembler-event-bridge
description: Caido-style real-time event bridge — polls findings inbox, filters noise, escalates alerts, writes to vault, and queues investigation tasks with attack surface prioritization.
---

# Assembler Event Bridge

## Purpose
Real-time findings pipeline inspired by Caido. Polls findings-inbox, applies noise filtering, escalates high-severity findings, and dispatches to investigation queue.

## Prerequisites
- findings-inbox directory with JSON findings
- investigation-queue.jsonl for task dispatch

## Core Workflow
1. **Polling**: Watch findings-inbox for new entries.
2. **Noise Filtering**: Apply escalation rules (DOM Sink/CORS/SSTI/SSRF/RCE etc).
3. **Vault Storage**: Write confirmed findings to vault.
4. **Investigation Queue**: Escalate HIGH/CRITICAL to investigation pipeline.
5. **Campaign Planning**: Prioritize attack surface by endpoint scoring.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Event bridge workflows
