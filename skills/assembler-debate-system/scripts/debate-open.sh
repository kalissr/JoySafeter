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
      echo 'debate-open.sh [--task-id <id>] [--auto]'
      exit 0
      ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

result="$({ python3 - "$WS" "$TASK_ID" "$AUTO" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

ws = Path(sys.argv[1])
task_id = sys.argv[2]
auto = sys.argv[3] == '1'
policy = json.loads((ws / 'memory/runtime/debate-policy.json').read_text(encoding='utf-8'))
state_path = ws / 'memory/runtime/debate-state.json'
queue_path = ws / 'memory/runtime/debate-queue.json'
score_path = ws / 'memory/runtime/debate-scoreboard.json'
registry = json.loads((ws / 'memory/runtime/task-registry.json').read_text(encoding='utf-8')) if (ws / 'memory/runtime/task-registry.json').exists() else {'tasks': []}
graph = json.loads((ws / 'memory/runtime/task-graph.json').read_text(encoding='utf-8')) if (ws / 'memory/runtime/task-graph.json').exists() else {'nodes': []}
state = json.loads(state_path.read_text(encoding='utf-8'))
queue = json.loads(queue_path.read_text(encoding='utf-8'))
score = json.loads(score_path.read_text(encoding='utf-8'))
registry_map = {item.get('id'): item for item in registry.get('tasks', [])}
node_map = {item.get('id'): item for item in graph.get('nodes', [])}
required_roles = policy.get('required_roles', ['recon', 'exploit', 'evolution'])
fast_types = set(policy.get('fast_track_change_types', []))
skip_ids = set(policy.get('skip_task_ids', []))
fast_prefixes = tuple(policy.get('fast_track_task_prefixes', []))
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')

def should_open(candidate_id: str) -> bool:
    if not candidate_id or candidate_id in skip_ids:
        return False
    record = state.get('active', {}).get(candidate_id)
    if record and record.get('status') not in {'archived'}:
        return False
    node = node_map.get(candidate_id, {})
    if not node:
        return False
    if not bool(node.get('debate_required', policy.get('default_required', True))):
        return False
    return node.get('debate_status', 'pending') in {'pending', 'revise_required'}

candidates = [task_id] if task_id else [node.get('id', '') for node in graph.get('nodes', []) if should_open(node.get('id', ''))] if auto else []
opened = []
for candidate_id in candidates:
    if not should_open(candidate_id):
        continue
    task = dict(registry_map.get(candidate_id, {}))
    node = dict(node_map.get(candidate_id, {}))
    change_type = task.get('change_type', node.get('change_type', 'task'))
    debate_id = f"deb-{dt.datetime.now(dt.timezone.utc).strftime('%Y%m%d%H%M%S')}-{candidate_id}"
    fast_track = change_type in fast_types or candidate_id.startswith(fast_prefixes)
    record = {
        'debate_id': debate_id,
        'task_id': candidate_id,
        'title': task.get('name', node.get('name', candidate_id)),
        'status': 'open',
        'round': 1,
        'required_roles': required_roles,
        'arguments': {},
        'rebuttal': {},
        'verdict': '',
        'verdict_reason': '',
        'fast_track': fast_track,
        'task_snapshot': {
            'change_type': change_type,
            'command': task.get('command', node.get('command', '')),
            'goal_ids': task.get('goal_ids', node.get('goal_ids', [])),
            'target_paths': task.get('target_paths', node.get('target_paths', [])),
            'priority': task.get('priority', node.get('priority', 50)),
        },
        'created_at': now,
        'updated_at': now,
    }
    state.setdefault('active', {})[candidate_id] = record
    state.setdefault('summary', {}).setdefault('opened', 0)
    state['summary']['opened'] += 1
    score.setdefault('counts', {}).setdefault('opened', 0)
    score['counts']['opened'] += 1
    active_dir = ws / 'memory/debate/active'
    active_dir.mkdir(parents=True, exist_ok=True)
    (active_dir / f'{debate_id}.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    (active_dir / f'{debate_id}.md').write_text(
        '\n'.join([
            f'# Debate {debate_id}',
            '',
            f'- task_id: `{candidate_id}`',
            f'- title: {record["title"]}',
            f'- status: `{record["status"]}`',
            f'- round: `{record["round"]}`',
            f'- fast_track: `{str(fast_track).lower()}`',
        ]) + '\n',
        encoding='utf-8',
    )
    items = [item for item in queue.get('items', []) if item.get('task_id') != candidate_id]
    items.append({'debate_id': debate_id, 'task_id': candidate_id, 'status': 'open', 'round': 1, 'updated_at': now})
    queue['items'] = items
    opened.append({'task_id': candidate_id, 'debate_id': debate_id})
state['generated_at'] = now
queue['generated_at'] = now
score['generated_at'] = now
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
score_path.write_text(json.dumps(score, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
for row in opened:
    print(json.dumps(row, ensure_ascii=False))
PY2
} )"

while IFS= read -r row; do
  [[ -z "$row" ]] && continue
  task_id="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["task_id"])' "$row")"
  debate_id="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["debate_id"])' "$row")"
  OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/agent-router.sh" debate --task-id "$task_id" --debate-id "$debate_id" >/dev/null 2>&1 || true
  echo "$row"
done <<< "$result"
