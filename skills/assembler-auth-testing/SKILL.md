---
name: assembler-auth-testing
description: Authentication surface testing with regression candidate generation, login template management, and multi-framework verification (SAML, OAuth, JWT, session-based).
---

# Assembler Auth Testing

## Purpose
Systematically test authentication surfaces — login flows, session management, JWT handling, authorization boundaries. Supports regression testing and template-based authenticated testing.

## Prerequisites
- curl for HTTP testing
- Auth credentials/tokens for target
- Browser automation for login flows

## Core Workflow
1. **Auth Surface Discovery**: Identify login, register, reset, MFA endpoints.
2. **Template Selection**: Choose/create auth template.
3. **Regression Testing**: Generate test cases from auth-targets baseline.
4. **Boundary Testing**: Protected vs public endpoint classification.
5. **Privilege Escalation**: Horizontal and vertical testing.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Auth testing workflows
