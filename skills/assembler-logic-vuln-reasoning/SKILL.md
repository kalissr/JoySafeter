---
name: assembler-logic-vuln-reasoning
description: LLM-driven multi-round logic vulnerability reasoning engine — Python executes HTTP requests while LLM makes strategic decisions in analyze-hypothesize-test-evaluate loops.
---

# Assembler Logic Vuln Reasoning

## Purpose
Find logic vulnerabilities that automated scanners miss. Uses an LLM as the strategic brain and Python as the execution engine, running multiple rounds of hypothesis-driven testing.

## Prerequisites
- LLM API access (OpenAI-compatible)
- Target URL with API endpoints
- Optional: authentication tokens

## Core Workflow
1. **Initial Analysis**: LLM analyzes target endpoints and formulates hypotheses.
2. **HTTP Execution**: Python sends crafted requests based on LLM instructions.
3. **Response Evaluation**: LLM evaluates responses and refines hypotheses.
4. **Multi-round Loop**: Repeat until vulnerability found or max rounds reached.
5. **Report**: Structured findings with evidence.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Reasoning loop definition
