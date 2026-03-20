#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

TASK_ID=""
AUTO=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-id) TASK_ID="$2"; shift 2 ;;
    --auto) AUTO=1; shift ;;
    -h|--help)
      echo 'debate-rebuttal.sh [--task-id <id>] [--auto]'
      exit 0
      ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

python3 - "$WS" "$TASK_ID" "$AUTO" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

ws = Path(sys.argv[1])
task_id = sys.argv[2]
auto = sys.argv[3] == '1'
state_path = ws / 'memory/runtime/debate-state.json'
queue_path = ws / 'memory/runtime/debate-queue.json'
state = json.loads(state_path.read_text(encoding='utf-8'))
queue = json.loads(queue_path.read_text(encoding='utf-8'))
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')

active = state.get('active', {})
items = [(task_id, active.get(task_id))] if task_id else [(key, value) for key, value in active.items() if value.get('status') in {'arguments_ready', 'collecting', 'revise_required'}] if auto else []
for current_task_id, record in items:
    if not record:
        continue
    arguments = record.get('arguments', {})
    if len(arguments) < 2:
        continue
    accepted = [role for role, payload in arguments.items() if payload.get('stance') in {'pro', 'amend'}]
    outstanding = sorted({flag for payload in arguments.values() for flag in payload.get('risk_flags', [])})
    record['rebuttal'] = {
        'role': 'main',
        'stance': 'judge',
        'claim_summary': '已汇总各方意见，并对高风险项要求受控执行与验证。',
        'accepted_roles': accepted,
        'outstanding_risks': outstanding,
        'confidence': 0.8,
        'next_action': 'heartbeat_judge',
        'generated_at': now,
    }
    record['status'] = 'judging'
    record['updated_at'] = now
    debate_id = record.get('debate_id', '')
    active_dir = ws / 'memory/debate/active'
    (active_dir / f'{debate_id}.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    queue['items'] = [item if item.get('task_id') != current_task_id else {'debate_id': debate_id, 'task_id': current_task_id, 'status': 'judging', 'round': record.get('round', 1), 'updated_at': now} for item in queue.get('items', [])]
state['generated_at'] = now
queue['generated_at'] = now
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'updated': [task for task, _ in items]}, ensure_ascii=False))
PY2
