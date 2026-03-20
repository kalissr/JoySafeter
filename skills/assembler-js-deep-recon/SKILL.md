---
name: assembler-js-deep-recon
description: Deep JavaScript mining — extracts hidden API endpoints, sensitive data, and tests for unauthorized access, WebSocket security, and storage exposure from frontend JS files.
---

# Assembler JS Deep Recon

## Purpose
Mine frontend JavaScript files for hidden API routes, credentials, and test discovered endpoints for unauthorized access.

## Prerequisites
- Node.js with Puppeteer
- Target web application URL

## Core Workflow
1. **JS Collection**: Extract all JS file URLs from page.
2. **Endpoint Mining**: Regex-extract API endpoints and secrets from JS.
3. **Unauthorized Access Testing**: Test discovered endpoints without auth.
4. **Cookie/CSP Audit**: Analyze security headers and cookie flags.
5. **WebSocket Testing**: Check WS connections for security issues.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - JS mining workflows
