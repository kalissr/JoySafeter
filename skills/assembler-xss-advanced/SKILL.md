---
name: assembler-xss-advanced
description: Advanced XSS verification chain — browser-based XSS trigger confirmation, SVG/HTML upload bypass, WAF evasion, and COS signed-URL exploitation.
---

# Assembler XSS Advanced

## Purpose
Advanced XSS verification beyond simple payload injection. Tests browser-based triggers, file upload bypasses, WAF evasion, and cloud storage exploitation.

## Core Workflow
1. **Basic Verification**: Monitor page.on('dialog') for alert triggers.
2. **SVG/HTML Upload**: Test file upload with SVG/HTML XSS payloads.
3. **COS Signed URL**: Exploit cloud storage signed URLs for XSS delivery.
4. **WAF Bypass**: Test encoding and obfuscation bypasses.
5. **Playwright Verification**: Cross-engine confirmation.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - XSS verification workflows
