---
name: assembler-sqli-verify
description: Second-order SQL injection verification through browser automation — injects payloads via profile fields and triggers execution through read operations.
---

# Assembler SQLi Verify

## Purpose
Verify second-order SQL injection by injecting payloads through profile fields (avatar, nickname, introduction) and triggering execution via read operations.

## Core Workflow
1. **Payload Injection**: Write SQL payloads to user profile fields.
2. **Trigger Read**: Access profile/search/user endpoints.
3. **Detection**: Check response time (blind) and data structure (UNION).
4. **Cleanup**: Restore original field values.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - SQLi verification workflows
