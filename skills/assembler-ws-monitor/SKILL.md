---
name: assembler-ws-monitor
description: WebSocket traffic security monitoring — detects JWT, API keys, SQL, and command injection patterns in WebSocket channels with automatic alerting.
---

# Assembler WS Monitor

## Purpose
Monitor WebSocket traffic for security-relevant patterns (JWT, API keys, SQL, command injection).

## Core Workflow
1. **Connection**: Connect to target WebSocket.
2. **Pattern Matching**: Scan messages for high-risk patterns.
3. **Alert**: Flag HIGH+ severity matches.
4. **Report**: Write findings to report.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Monitoring workflows
