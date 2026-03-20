#!/usr/bin/env bash
# queue-whitebox-followups.sh — 根据高分 source-transfer-sink coverage 卡片自动派生 exploit 跟进任务
set -euo pipefail

CARDS_JSON="${OPENCLAW_STS_COVERAGE_JSON:-/root/.openclaw/workspace/memory/runtime/source-transfer-sink-coverage-latest.json}"
OUT_JSON="/root/.openclaw/workspace/memory/runtime/whitebox-followup-queue.json"
OUT_MD="/root/.openclaw/workspace/memory/runtime/whitebox-followup-queue.md"
MAX_TASKS=4
MIN_SCORE=0.65
DISPATCH_NOW=1

usage() {
  cat <<USAGE
queue-whitebox-followups.sh — 根据高分白盒卡自动派生 exploit 跟进任务

用法:
  queue-whitebox-followups.sh [--cards-json f] [--out-json f] [--out-md f] [--max 4] [--min-score 0.65] [--no-dispatch]
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cards-json) CARDS_JSON="$2"; shift 2 ;;
    --out-json) OUT_JSON="$2"; shift 2 ;;
    --out-md) OUT_MD="$2"; shift 2 ;;
    --max) MAX_TASKS="$2"; shift 2 ;;
    --min-score) MIN_SCORE="$2"; shift 2 ;;
    --no-dispatch) DISPATCH_NOW=0; shift ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -f "$CARDS_JSON" ]] || { echo "[ERROR] 卡片文件不存在: $CARDS_JSON"; exit 1; }
mkdir -p "$(dirname "$OUT_JSON")"

python3 - "$CARDS_JSON" "$OUT_JSON" "$OUT_MD" "$MAX_TASKS" "$MIN_SCORE" "$DISPATCH_NOW" <<'PY'
from __future__ import annotations
import json
import sys
from pathlib import Path
from datetime import datetime, timezone

cards_path = Path(sys.argv[1])
out_json = Path(sys.argv[2])
out_md = Path(sys.argv[3])
max_tasks = int(sys.argv[4])
min_score = float(sys.argv[5])
dispatch_now = sys.argv[6] == '1'
ws = Path('/root/.openclaw/workspace')
bus = ws / 'message-bus'
inbox_dir = bus / 'inbox' / 'exploit'
outbox_dir = bus / 'outbox' / 'main'
inbox_dir.mkdir(parents=True, exist_ok=True)
outbox_dir.mkdir(parents=True, exist_ok=True)
old_queue = json.loads(out_json.read_text(encoding='utf-8')) if out_json.exists() else {'generated_at': '', 'source_cards_file': '', 'items': []}
old_map = {}
used_task_ids = set()
for item in old_queue.get('items', []):
    fp = item.get('fingerprint', '')
    if fp and fp not in old_map:
        old_map[fp] = item
    if item.get('task_id'):
        used_task_ids.add(item['task_id'])
for p in list(inbox_dir.glob('t-*.json')) + list(outbox_dir.glob('t-*.json')):
    used_task_ids.add(p.stem)

cards_payload = json.loads(cards_path.read_text(encoding='utf-8'))
cards = sorted(cards_payload.get('cards', []), key=lambda c: (-float(c.get('ranking_score', 0.0)), c.get('family', ''), c.get('candidate_id', '')))
selected = []
for card in cards:
    if float(card.get('ranking_score', 0.0)) < min_score:
        continue
    fingerprint = f"{card.get('family','')}|{card.get('candidate_id','')}|{card.get('source_path','')}|{card.get('sink_path','')}"
    selected.append((fingerprint, card))
    if len(selected) >= max_tasks:
        break

def next_task_id() -> str:
    base = datetime.now(timezone.utc).strftime('t-%Y%m%d-exploit-')
    suffix = 1
    while True:
        tid = f"{base}{suffix:03d}"
        if tid not in used_task_ids:
            used_task_ids.add(tid)
            return tid
        suffix += 1

queued = []
newly_dispatched = []
for fingerprint, card in selected:
    existing = old_map.get(fingerprint)
    if existing:
        queued.append(existing)
        continue

    path = card.get('path', '')
    method = card.get('method', '')
    family = card.get('family', 'unknown')
    report_path = f"memory/scans/whitebox-followup-{family}-{Path((card.get('source_path') or 'unknown')).stem}.md"
    payload = {
        'task': 'validate-whitebox-card',
        'source': 'source-transfer-sink-coverage',
        'family': family,
        'ranking_score': card.get('ranking_score', 0.0),
        'severity': card.get('severity', 'unknown'),
        'path': path,
        'method': method,
        'source_path': card.get('source_path', ''),
        'sink_path': card.get('sink_path', ''),
        'runtime_target': card.get('runtime_target', ''),
        'target_route': card.get('target_route', ''),
        'target_method': card.get('target_method', ''),
        'required_auth_state': card.get('required_auth_state', 'unknown'),
        'exploit_hypothesis': card.get('exploit_hypothesis', ''),
        'verification_scripts': card.get('verification_scripts', []),
        'report_rule': card.get('report_rule', ''),
        'fix_patterns': card.get('fix_patterns', []),
        'evidence_files': card.get('evidence_files', []),
        'notes': {
            'reachability_score': card.get('reachability_score', 0.0),
            'guard_quality_score': card.get('guard_quality_score', 0.0),
            'exploit_clarity_score': card.get('exploit_clarity_score', 0.0),
            'noise_flags': card.get('noise_flags', []),
        },
        'followup_goal': '先做浏览器/动态验证，再决定是否进入 report gate',
        'suggested_report_path': report_path,
    }
    task_id = next_task_id()
    item = {
        'fingerprint': fingerprint,
        'task_id': task_id,
        'family': family,
        'ranking_score': card.get('ranking_score', 0.0),
        'severity': card.get('severity', 'unknown'),
        'path': path,
        'method': method,
        'source_path': card.get('source_path', ''),
        'sink_path': card.get('sink_path', ''),
        'report_path': report_path,
        'status': 'queued' if dispatch_now else 'planned',
        'created_at': datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'noise_flags': card.get('noise_flags', []),
        'verification_scripts': card.get('verification_scripts', []),
    }
    if dispatch_now:
        msg = {
            'task_id': task_id,
            'msg_type': 'task',
            'from': 'main',
            'to': 'exploit',
            'issued_at': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
            'priority': 'high',
            'classification': 'INTERNAL',
            'deadline': '',
            'status': 'queued',
            'payload': payload,
        }
        for target in [inbox_dir / f'{task_id}.json', outbox_dir / f'{task_id}.json']:
            target.write_text(json.dumps(msg, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        newly_dispatched.append(task_id)
    queued.append(item)

queue = {
    'generated_at': datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'source_cards_file': str(cards_path),
    'items': queued,
}
out_json.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

lines = [
    '# Whitebox Followup Queue',
    '',
    f'- source_cards_file: `{cards_path}`',
    f'- total_items: `{len(queue.get("items", []))}`',
    f'- newly_dispatched: `{len(newly_dispatched)}`',
    '',
]
for item in queue.get('items', []):
    lines.append(f"- `{item.get('task_id','')}` | {item.get('family','unknown')} | score={item.get('ranking_score',0.0)} | `{item.get('method','')} {item.get('path','')}` | status={item.get('status','')}")
out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(json.dumps({'newly_dispatched': len(newly_dispatched), 'queue_file': str(out_json), 'report_file': str(out_md), 'items': queued}, ensure_ascii=False, indent=2))
PY
