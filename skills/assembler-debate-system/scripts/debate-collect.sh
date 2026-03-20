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
      echo 'debate-collect.sh [--task-id <id>] [--auto]'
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
policy = json.loads((ws / 'memory/runtime/debate-policy.json').read_text(encoding='utf-8'))
state_path = ws / 'memory/runtime/debate-state.json'
queue_path = ws / 'memory/runtime/debate-queue.json'
score_path = ws / 'memory/runtime/debate-scoreboard.json'
state = json.loads(state_path.read_text(encoding='utf-8'))
queue = json.loads(queue_path.read_text(encoding='utf-8'))
score = json.loads(score_path.read_text(encoding='utf-8'))
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
required_roles = policy.get('required_roles', ['recon', 'exploit', 'evolution'])
high_risk_types = set(policy.get('high_risk_change_types', []))

def targets():
    active = state.get('active', {})
    if task_id:
        record = active.get(task_id)
        return [(task_id, record)] if record else []
    if not auto:
        return []
    rows = []
    for key, record in active.items():
        if record.get('status') in {'open', 'collecting', 'revise_required'}:
            rows.append((key, record))
    return rows

for current_task_id, record in targets():
    if not record:
        continue
    snapshot = record.get('task_snapshot', {})
    change_type = snapshot.get('change_type', 'task')
    goal_ids = snapshot.get('goal_ids') or []
    target_paths = snapshot.get('target_paths') or []
    command = snapshot.get('command', '')
    risk_flags = []
    if change_type in high_risk_types:
        risk_flags.append('high_risk_change_type')
    if 'auth' in current_task_id or 'exploit' in current_task_id:
        risk_flags.append('security_sensitive')
    arguments = record.setdefault('arguments', {})
    for role in required_roles:
        if role in arguments:
            continue
        if role == 'recon':
            stance = 'pro'
            claim = '任务上下文、目标路径和执行命令已经具备，可进入受控执行。'
            role_risks = risk_flags[:]
            next_action = 'continue_with_execution_gate'
        elif role == 'exploit':
            stance = 'con'
            claim = '需要确认误报、破坏性影响和高风险路径是否已被显式回应。'
            role_risks = risk_flags[:] + ['needs_risk_response']
            next_action = 'require_rebuttal'
        else:
            stance = 'amend'
            claim = '建议优先复用已有技能、模板和最小改动路径，降低回归面。'
            role_risks = risk_flags[:]
            next_action = 'tighten_scope'
        arguments[role] = {
            'role': role,
            'stance': stance,
            'claim_summary': claim,
            'evidence_refs': goal_ids + target_paths,
            'risk_flags': role_risks,
            'confidence': 0.76 if role != 'exploit' else 0.82,
            'next_action': next_action,
            'generated_at': now,
            'command_seen': bool(command),
        }
        score.setdefault('role_stats', {}).setdefault(role, {'arguments': 0, 'adopted': 0})
        score['role_stats'][role]['arguments'] = int(score['role_stats'][role].get('arguments', 0)) + 1
    record['status'] = 'collecting'
    if len(arguments) >= int(policy.get('min_argument_roles', 2)):
        record['status'] = 'arguments_ready'
    record['updated_at'] = now
    debate_id = record.get('debate_id', '')
    active_dir = ws / 'memory/debate/active'
    (active_dir / f'{debate_id}.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    queue['items'] = [item if item.get('task_id') != current_task_id else {'debate_id': debate_id, 'task_id': current_task_id, 'status': record['status'], 'round': record.get('round', 1), 'updated_at': now} for item in queue.get('items', [])]
state['generated_at'] = now
queue['generated_at'] = now
score['generated_at'] = now
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
score_path.write_text(json.dumps(score, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'updated': [task for task, _ in targets()]}, ensure_ascii=False))
PY2
