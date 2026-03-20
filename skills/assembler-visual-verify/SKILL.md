---
name: assembler-visual-verify
description: Browser-level vulnerability verification using Puppeteer/Chromium — renders real pages, captures screenshots, confirms or filters false positives with authentication template support.
---

# Assembler Visual Verify

## Purpose
Provide browser-level confirmation of vulnerability findings by rendering pages in real Chromium, detecting actual vulnerability manifestation, and capturing screenshot evidence.

## Prerequisites
- Node.js 18+ with puppeteer-core
- Chromium browser installed
- Auth templates for authenticated testing (optional)

## Core Workflow
1. **URL Loading**: Navigate with optional authentication.
2. **Check Execution**: Run mode-specific verification (access_control/xss/content/general).
3. **Evidence Capture**: Screenshot page state.
4. **Result Classification**: Output confirmed/false_positive/pending JSON.

## Verification Modes
| Mode | Description | Evidence |
|------|-------------|----------|
| access_control | Detect redirect-to-login false positives | Page content analysis |
| xss | Monitor dialog events for XSS trigger | Alert capture |
| content | Verify rendered content matches expected | DOM inspection |
| general | General page state verification | Screenshot |

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Verification workflows
