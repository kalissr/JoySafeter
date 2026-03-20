---
name: assembler-investigation
description: Investigation pipeline dispatching findings to specialized hunter scripts (XSS, SQLi, CORS, secrets, SSRF) for expert-level verification.
---

# Assembler Investigation Pipeline

## Purpose
Dispatch investigation queue items to specialized hunter scripts for expert verification.

## Prerequisites
- investigation-queue.jsonl with pending items
- Hunter scripts for each vulnerability type

## Core Workflow
1. **Queue Reading**: Load pending items from investigation-queue.
2. **Hunter Routing**: Map finding type to specialized hunter script.
3. **Batch Processing**: Group by host, max 5 per group.
4. **Execution**: Run hunter script with finding context.
5. **Result Writeback**: Update findings and report.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Investigation workflows
