---
name: assembler-whitebox-analysis
description: White-box source code analysis — builds code indices, extracts source-sink paths, plans attack vectors, correlates static findings with dynamic candidates, generates evidence cards.
---

# Assembler Whitebox Analysis

## Purpose
Systematic white-box analysis when source code is available. Build code index, extract source/sink/guard paths, plan attack vectors, and correlate with dynamic candidates.

## Prerequisites
- Target source code accessible
- ripgrep, semgrep for code analysis

## Core Workflow
1. **Code Index Build**: Scan source tree, index files by type/function/class.
2. **Path Extraction**: Extract source→transfer→sink paths.
3. **Attack Path Planning**: Generate exploit hypotheses.
4. **Static Correlation**: Correlate static paths with dynamic candidates.
5. **Evidence Cards**: Structured evidence card skeletons.
6. **Follow-up Queue**: Auto-derive exploit tasks from high-score cards.

## References
- `references/tools.md` - Tool signatures
- `references/workflows.md` - Analysis workflows
