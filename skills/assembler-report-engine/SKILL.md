---
name: assembler-report-engine
description: Strict report generation with "No exploit, no report" gating — only findings with dynamic exploitation evidence enter the final structured penetration test report.
---

# Assembler Report Engine

## Purpose
Generate structured penetration test reports with strict evidence gating. Core principle: "No exploit, no report."

## Prerequisites
- Completed verification pipeline output
- Policy check results and exploit evidence files

## Core Workflow
1. **Evidence Collection**: Gather exploit results, screenshots, confirmations.
2. **Report Gating**: Filter through report-gate.sh (requires exploit evidence).
3. **Priority Ranking**: Score confirmed findings by severity and impact.
4. **Report Rendering**: Structured Markdown with details, evidence, remediation.
5. **Evidence Merging**: Merge exploit receipts into audit report.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Report workflows
