#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

TASK_ID=""
AUTO=0
FORCE_VERDICT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-id) TASK_ID="$2"; shift 2 ;;
    --auto) AUTO=1; shift ;;
    --force-verdict) FORCE_VERDICT="$2"; shift 2 ;;
    -h|--help)
      echo 'debate-judge.sh [--task-id <id>] [--auto] [--force-verdict approve|fast_approve|revise|reject|escalate]'
      exit 0
      ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

python3 - "$WS" "$TASK_ID" "$AUTO" "$FORCE_VERDICT" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

ws = Path(sys.argv[1])
task_id = sys.argv[2]
auto = sys.argv[3] == '1'
force_verdict = sys.argv[4]
policy = json.loads((ws / 'memory/runtime/debate-policy.json').read_text(encoding='utf-8'))
state_path = ws / 'memory/runtime/debate-state.json'
queue_path = ws / 'memory/runtime/debate-queue.json'
score_path = ws / 'memory/runtime/debate-scoreboard.json'
state = json.loads(state_path.read_text(encoding='utf-8'))
queue = json.loads(queue_path.read_text(encoding='utf-8'))
score = json.loads(score_path.read_text(encoding='utf-8'))
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
min_roles = int(policy.get('min_argument_roles', 2))
max_rounds = int(policy.get('max_rounds', 2))
high_risk_types = set(policy.get('high_risk_change_types', []))

def targets():
    active = state.get('active', {})
    if task_id:
        record = active.get(task_id)
        return [(task_id, record)] if record else []
    if not auto:
        return []
    return [(key, value) for key, value in active.items() if value.get('status') in {'judging', 'arguments_ready', 'collecting', 'revise_required'}]

for current_task_id, record in targets():
    if not record:
        continue
    arguments = record.get('arguments', {})
    rebuttal = record.get('rebuttal', {})
    snapshot = record.get('task_snapshot', {})
    change_type = snapshot.get('change_type', 'task')
    command = snapshot.get('command', '')
    round_no = int(record.get('round', 1))
    all_risks = sorted({flag for payload in arguments.values() for flag in payload.get('risk_flags', [])})
    unresolved = 'needs_risk_response' in all_risks and round_no < max_rounds and not rebuttal
    high_risk = change_type in high_risk_types or 'security_sensitive' in all_risks
    verdict = force_verdict
    reason = ''
    if not verdict:
        if not command:
            verdict = 'reject'
            reason = 'task command missing'
        elif len(arguments) < min_roles:
            verdict = 'revise'
            reason = 'insufficient debate arguments'
        elif record.get('fast_track') and not high_risk:
            verdict = 'fast_approve'
            reason = 'fast-track low-risk task'
        elif unresolved:
            verdict = 'revise'
            reason = 'risk flags require explicit response'
        elif high_risk and round_no >= max_rounds and 'needs_risk_response' in all_risks:
            verdict = 'escalate'
            reason = 'high-risk task exceeded revise budget'
        else:
            verdict = 'approve'
            reason = 'sufficient arguments and rebuttal coverage'
    record['verdict'] = verdict
    record['verdict_reason'] = reason or force_verdict or 'manual verdict'
    record['updated_at'] = now
    if verdict == 'revise':
        record['status'] = 'revise_required'
        record['round'] = round_no + 1
    elif verdict in {'approve', 'fast_approve'}:
        record['status'] = 'approved'
    elif verdict == 'reject':
        record['status'] = 'rejected'
    else:
        record['status'] = 'escalated'
    state.setdefault('history', {})[current_task_id] = {
        'debate_id': record.get('debate_id', ''),
        'task_id': current_task_id,
        'status': record['status'],
        'verdict': verdict,
        'verdict_reason': record['verdict_reason'],
        'round': record.get('round', round_no),
        'updated_at': now,
        'task_snapshot': snapshot,
    }
    score.setdefault('counts', {})
    score['counts']['judged'] = int(score['counts'].get('judged', 0)) + 1
    if verdict == 'approve':
        score['counts']['approved'] = int(score['counts'].get('approved', 0)) + 1
    elif verdict == 'fast_approve':
        score['counts']['fast_approved'] = int(score['counts'].get('fast_approved', 0)) + 1
    elif verdict == 'revise':
        score['counts']['revised'] = int(score['counts'].get('revised', 0)) + 1
    elif verdict == 'reject':
        score['counts']['rejected'] = int(score['counts'].get('rejected', 0)) + 1
    else:
        score['counts']['escalated'] = int(score['counts'].get('escalated', 0)) + 1
    if high_risk:
        score['counts']['high_risk_cases'] = int(score['counts'].get('high_risk_cases', 0)) + 1
        exploit = arguments.get('exploit', {})
        if 'needs_risk_response' in exploit.get('risk_flags', []) or 'security_sensitive' in exploit.get('risk_flags', []):
            score['counts']['high_risk_catches'] = int(score['counts'].get('high_risk_catches', 0)) + 1
    rebuttal_roles = set(rebuttal.get('accepted_roles', []))
    for role in ('recon', 'exploit', 'evolution'):
        if role in rebuttal_roles:
            score.setdefault('role_stats', {}).setdefault(role, {'arguments': 0, 'adopted': 0})
            score['role_stats'][role]['adopted'] = int(score['role_stats'][role].get('adopted', 0)) + 1
    debate_id = record.get('debate_id', '')
    active_dir = ws / 'memory/debate/active'
    (active_dir / f'{debate_id}.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    queue['items'] = [item if item.get('task_id') != current_task_id else {'debate_id': debate_id, 'task_id': current_task_id, 'status': record['status'], 'round': record.get('round', round_no), 'updated_at': now} for item in queue.get('items', [])]
state['generated_at'] = now
score['generated_at'] = now
queue['generated_at'] = now
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
score_path.write_text(json.dumps(score, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'updated': [task for task, _ in targets()]}, ensure_ascii=False))
PY2
