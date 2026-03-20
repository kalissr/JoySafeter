---
name: assembler-triage-policy
description: Vulnerability triage gate enforcing attacker/server/impact triple classification, policy-based filtering, and controlled exploit execution for approved candidates.
---

# Assembler Triage & Policy

## Purpose
Classify and filter vulnerability candidates through a strict triage pipeline. Every finding must have an attacker/server/impact triple. Policy checker distinguishes intended behavior from actual vulnerabilities.

## Prerequisites
- Scan results or manual findings
- White-box signals (optional)

## Core Workflow
1. **Triage Gate**: Force attacker/server/impact triple.
2. **Policy Check**: Classify as intended_behavior/bug/vulnerability_candidate/needs_manual_review.
3. **Exploit Execution**: Controlled validation for approved candidates.

## Triage Classification
| Category | Description | Action |
|----------|-------------|--------|
| intended_behavior | Feature working as designed | Close |
| bug_not_vulnerability | Bug without security impact | Report as bug |
| vulnerability_candidate | Security impact with attacker model | Proceed to exploit |
| needs_manual_review | Ambiguous | Escalate |

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Triage workflows
