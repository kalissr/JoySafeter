#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

LATEST_LEARNING="$(ls -1t "$WS"/memory/learning/????-??-??.md 2>/dev/null | head -n 1 || true)"
OUTFILE="$WS/memory/innovation/distilled-$(today_utc).json"

[[ -n "$LATEST_LEARNING" ]] || { echo '[ERROR] no learning summary found' >&2; exit 1; }

python3 - "$LATEST_LEARNING" "$OUTFILE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import re
import sys

text = Path(sys.argv[1]).read_text(encoding='utf-8', errors='ignore')
items = []
current = None
candidate_title = None
candidate_reason = ''
current_refined = None
refined_actions = {}
section = ''

for raw in text.splitlines():
    line = raw.strip()
    if line.startswith('## '):
        section = line[3:].strip()
        continue
    if section == '高价值条目二次精炼' and line.startswith('### 精炼 '):
        current_refined = line.split(':', 1)[1].strip() if ':' in line else line
        refined_actions.setdefault(current_refined, [])
        continue
    if section == '高价值条目二次精炼' and current_refined and line.startswith('- 建议下一步动作:'):
        refined_actions[current_refined].append(line.split(':', 1)[1].strip())
        continue
    if section == '值得提升到 skills/ 的候选' and line.startswith('### 候选 '):
        if candidate_title:
            items.append((candidate_title, candidate_reason))
        candidate_title = line.split(':', 1)[1].strip() if ':' in line else line
        candidate_reason = ''
        continue
    if section == '值得提升到 skills/ 的候选' and candidate_title and line.startswith('- 建议沉淀方向:'):
        candidate_reason = line.split(':', 1)[1].strip()

if candidate_title:
    items.append((candidate_title, candidate_reason))

payload_items = []
for idx, (title, direction) in enumerate(items[:5], 1):
    category = 'newCapability'
    lower = title.lower()
    if 'xss' in lower or 'upload' in lower or 'saml' in lower or 'oauth' in lower:
        category = 'qualityUpgrade'
    payload_items.append({
        'id': f'innovation-{idx}',
        'category': category,
        'title': title,
        'evidence': [direction] if direction else [],
        'experiment': refined_actions.get(title, ['Create a minimal implementation experiment'])[0],
        'proposed_skill': direction,
    })

if not payload_items:
    fallback = []
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith('- 标题: '):
            fallback.append(line.split(':', 1)[1].strip())
    for idx, title in enumerate(fallback[:5], 1):
        payload_items.append({
            'id': f'innovation-{idx}',
            'category': 'workflowOptimization',
            'title': title,
            'evidence': [],
            'experiment': f'Create a minimal implementation for: {title}',
            'proposed_skill': '',
        })

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'signals': [item['title'] for item in payload_items],
    'items': payload_items,
}
Path(sys.argv[2]).write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
PY2
