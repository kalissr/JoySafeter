#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

TASK_ID=""
AUTO=0
FINAL_STATUS=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-id) TASK_ID="$2"; shift 2 ;;
    --auto) AUTO=1; shift ;;
    --final-status) FINAL_STATUS="$2"; shift 2 ;;
    -h|--help)
      echo 'debate-archive.sh [--task-id <id>] [--auto] [--final-status success|failed]'
      exit 0
      ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

python3 - "$WS" "$TASK_ID" "$AUTO" "$FINAL_STATUS" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import shutil
import sys

ws = Path(sys.argv[1])
task_id = sys.argv[2]
auto = sys.argv[3] == '1'
final_status = sys.argv[4]
state_path = ws / 'memory/runtime/debate-state.json'
queue_path = ws / 'memory/runtime/debate-queue.json'
score_path = ws / 'memory/runtime/debate-scoreboard.json'
state = json.loads(state_path.read_text(encoding='utf-8'))
queue = json.loads(queue_path.read_text(encoding='utf-8'))
score = json.loads(score_path.read_text(encoding='utf-8'))
now = dt.datetime.now(dt.timezone.utc)
now_str = now.strftime('%Y-%m-%d %H:%M:%S UTC')
archive_dir = ws / 'memory/debate/archive' / now.strftime('%Y-%m-%d')
archive_dir.mkdir(parents=True, exist_ok=True)

active = state.get('active', {})
if task_id:
    rows = [(task_id, active.get(task_id))]
elif auto:
    rows = [(key, value) for key, value in active.items() if value.get('status') in {'rejected', 'escalated'}]
else:
    rows = []

for current_task_id, record in rows:
    if not record:
        continue
    if record.get('status') not in {'approved', 'rejected', 'escalated'} and not final_status:
        continue
    debate_id = record.get('debate_id', '')
    record['archived_at'] = now_str
    if final_status:
        record['final_status'] = final_status
        if record.get('verdict') in {'approve', 'fast_approve'} and final_status == 'success':
            score.setdefault('counts', {})['executed_success_after_approval'] = int(score.setdefault('counts', {}).get('executed_success_after_approval', 0)) + 1
    src_json = ws / 'memory/debate/active' / f'{debate_id}.json'
    src_md = ws / 'memory/debate/active' / f'{debate_id}.md'
    (archive_dir / f'{debate_id}.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    (archive_dir / f'{debate_id}.md').write_text(
        '\n'.join([
            f'# Debate {debate_id}',
            '',
            f'- task_id: `{current_task_id}`',
            f'- verdict: `{record.get("verdict", "")}`',
            f'- final_status: `{record.get("final_status", "")}`',
            f'- archived_at: `{record.get("archived_at", "")}`',
            '',
            f'Reason: {record.get("verdict_reason", "")}',
        ]) + '\n',
        encoding='utf-8',
    )
    if src_json.exists():
        src_json.unlink()
    if src_md.exists():
        src_md.unlink()
    record['status'] = 'archived'
    state.setdefault('history', {})[current_task_id] = {
        'debate_id': debate_id,
        'task_id': current_task_id,
        'status': 'archived',
        'verdict': record.get('verdict', ''),
        'verdict_reason': record.get('verdict_reason', ''),
        'final_status': record.get('final_status', ''),
        'updated_at': now_str,
        'task_snapshot': record.get('task_snapshot', {}),
    }
    active.pop(current_task_id, None)
    queue['items'] = [item for item in queue.get('items', []) if item.get('task_id') != current_task_id]
    score.setdefault('counts', {})['archived'] = int(score.setdefault('counts', {}).get('archived', 0)) + 1
state['generated_at'] = now_str
queue['generated_at'] = now_str
score['generated_at'] = now_str
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
score_path.write_text(json.dumps(score, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'archived': [task for task, _ in rows]}, ensure_ascii=False))
PY2
