---
name: assembler-recon-pipeline
description: Complete reconnaissance pipeline integrating subdomain discovery, port scanning, HTTP probing, FOFA asset mapping, JS endpoint extraction, and structured report generation.
---

# Assembler Recon Pipeline

## Purpose
Establish a comprehensive attack surface baseline for a target. Integrates multiple reconnaissance tools into a single automated pipeline producing structured output for downstream vulnerability routing.

## Prerequisites
- httpx, subfinder, nuclei, katana, naabu installed
- FOFA API credentials (optional)
- Network access to target

## Core Workflow
1. **Subdomain Enumeration**: subfinder passive discovery.
2. **HTTP Probing**: httpx live host detection with tech fingerprinting.
3. **Port Scanning**: naabu top-1000 TCP ports.
4. **Vulnerability Scanning**: nuclei critical/high templates.
5. **API Inventory**: Interface detection and JS endpoint extraction.
6. **FOFA Enrichment**: Related asset and side-target discovery.
7. **Report**: pipeline-report.md summary.

## Tool Categories
| Category | Tools | Purpose |
|----------|-------|---------|
| Subdomain | subfinder | Passive enumeration |
| HTTP | httpx | Live host probing, tech detection |
| Ports | naabu | TCP port scanning |
| Scanning | nuclei | Template-based vulnerability detection |
| Assets | asset-fofa.sh, asset-stack.sh | FOFA and unified collection |
| JS Mining | asset-js-endpoints.sh | Hidden endpoint extraction |
| Web Scraping | asset-web-scrape.sh | SPA-aware deep scraping |

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Recon workflow phases
