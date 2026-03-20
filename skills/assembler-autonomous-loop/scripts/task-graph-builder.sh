#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

REGISTRY="$WS/memory/runtime/task-registry.json"
PLANNED="$WS/memory/runtime/planned-goals.json"
STATE="$WS/memory/runtime/task-state.json"
POLICY="$WS/memory/runtime/decision-policy.json"
DEBATE_POLICY="$WS/memory/runtime/debate-policy.json"
DEBATE_STATE="$WS/memory/runtime/debate-state.json"
OUTFILE="$WS/memory/runtime/task-graph.json"

python3 - "$REGISTRY" "$PLANNED" "$STATE" "$POLICY" "$DEBATE_POLICY" "$DEBATE_STATE" "$OUTFILE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

registry = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'tasks': []}
planned = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')).get('items', []) if Path(sys.argv[2]).exists() else []
state = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'tasks': {}}
policy = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {}
debate_policy = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'default_required': True, 'fast_track_change_types': []}
debate_state = json.loads(Path(sys.argv[6]).read_text(encoding='utf-8')) if Path(sys.argv[6]).exists() else {'active': {}, 'history': {}}
outfile = Path(sys.argv[7])

goal_order = {item['id']: idx for idx, item in enumerate(planned)}
goal_scores = {item['id']: float(item.get('score', 0.0)) for item in planned}
now = dt.datetime.now(dt.timezone.utc)
policy_task = policy.get('task_policy', {})
dep_prior = int(policy_task.get('deprioritize_after_failures', 2))
quarantine_after = int(policy_task.get('quarantine_after_failures', 4))
success_window = int(policy_task.get('success_boost_window_hours', 24))
cooldown_penalty_weight = float(policy_task.get('cooldown_penalty_weight', 0.15))
fast_types = set(debate_policy.get('fast_track_change_types', []))
default_required = bool(debate_policy.get('default_required', True))
skip_task_ids = set(debate_policy.get('skip_task_ids', []))
active_debates = debate_state.get('active', {})
history_debates = debate_state.get('history', {})

nodes = []
for task in registry.get('tasks', []):
    task_state = state.get('tasks', {}).get(task['id'], {})
    goal_ids = task.get('goal_ids', [])
    best_goal_idx = min((goal_order.get(goal_id, 9999) for goal_id in goal_ids), default=9999)
    goal_score = max((goal_scores.get(goal_id, 0.0) for goal_id in goal_ids), default=0.0)
    deps = task.get('dependencies', [])
    blocked_by = []
    for dep in deps:
        dep_state = state.get('tasks', {}).get(dep, {})
        dep_satisfied = dep_state.get('status') in {'ok', 'promoted'} or bool(dep_state.get('last_success_at'))
        if not dep_satisfied:
            blocked_by.append(dep)

    base_priority = int(task.get('priority', 50))
    expected_value = float(task.get('expected_value', round(base_priority / 100.0, 2)))
    failure_cost = float(task.get('failure_cost', 0.5))
    consecutive_failures = int(task_state.get('consecutive_failures', 0))
    kernel_managed = bool(task.get('kernel_managed', False))
    change_type = task.get('change_type', 'task')

    status = 'eligible' if task.get('enabled', True) and not blocked_by else ('blocked' if blocked_by else 'disabled')
    reason = ''
    cooldown = int(task.get('cooldown_minutes', 15))
    cooldown_penalty = 0.0
    last_run = task_state.get('last_run_at')
    if status == 'eligible' and last_run:
        try:
            last_dt = dt.datetime.strptime(last_run, '%Y-%m-%d %H:%M:%S UTC').replace(tzinfo=dt.timezone.utc)
            delta = (now - last_dt).total_seconds() / 60.0
            if delta < cooldown:
                status = 'cooldown'
                reason = f'cooldown {delta:.1f}/{cooldown}'
                cooldown_penalty = max((cooldown - delta) / max(cooldown, 1), 0.0) * cooldown_penalty_weight
        except ValueError:
            pass

    policy_state = 'normal'
    if consecutive_failures >= quarantine_after:
        status = 'quarantined'
        reason = f'failure quarantine {consecutive_failures}/{quarantine_after}'
        policy_state = 'quarantined'
    elif consecutive_failures >= dep_prior and status not in {'blocked', 'disabled', 'cooldown'}:
        policy_state = 'deprioritized'
        reason = reason or f'deprioritized after {consecutive_failures} failures'

    success_boost = 0.0
    last_success_at = task_state.get('last_success_at')
    if last_success_at:
        try:
            success_dt = dt.datetime.strptime(last_success_at, '%Y-%m-%d %H:%M:%S UTC').replace(tzinfo=dt.timezone.utc)
            age_hours = (now - success_dt).total_seconds() / 3600.0
            if age_hours <= success_window:
                success_boost = max((success_window - age_hours) / max(success_window, 1), 0.0)
        except ValueError:
            pass

    dynamic_score = round(goal_score * 10.0 + base_priority * 0.5 + expected_value * 10.0 + success_boost * 5.0 - consecutive_failures * failure_cost * 6.0 - cooldown_penalty * 10.0, 3)
    if policy_state == 'deprioritized':
        dynamic_score = round(dynamic_score - 5.0, 3)
    if policy_state == 'quarantined':
        dynamic_score = round(dynamic_score - 20.0, 3)

    debate_required = task.get('debate_required', default_required) and task['id'] not in skip_task_ids
    debate_record = active_debates.get(task['id']) or history_debates.get(task['id']) or {}
    debate_status = debate_record.get('status', 'not_required' if not debate_required else 'pending')
    verdict = debate_record.get('verdict', '')
    debate_id = debate_record.get('debate_id', '')
    debate_round = int(debate_record.get('round', 0) or 0)
    debate_deadline = debate_record.get('updated_at', '')

    if status == 'eligible' and debate_required:
        if verdict in {'approve', 'fast_approve'} or debate_status == 'archived' and history_debates.get(task['id'], {}).get('verdict') in {'approve', 'fast_approve'}:
            pass
        elif debate_status in {'judging'}:
            status = 'debate_judging'
            reason = 'debate awaiting verdict'
        elif debate_status in {'collecting', 'open', 'arguments_ready'}:
            status = 'debate_collecting'
            reason = 'debate arguments in progress'
        elif debate_status == 'revise_required':
            status = 'revise_required'
            reason = debate_record.get('verdict_reason', 'debate requested revision')
        elif debate_status == 'rejected':
            status = 'rejected'
            reason = debate_record.get('verdict_reason', 'debate rejected execution')
        elif debate_status == 'escalated':
            status = 'escalated'
            reason = debate_record.get('verdict_reason', 'debate escalated')
        elif change_type in fast_types and not debate_id:
            status = 'debate_pending'
            reason = 'debate fast-track not opened yet'
        else:
            status = 'debate_pending'
            reason = 'debate approval required before execution'

    nodes.append({
        'id': task['id'],
        'name': task.get('name', task['id']),
        'priority': base_priority,
        'effective_priority': round(dynamic_score, 3),
        'goal_ids': goal_ids,
        'goal_score': round(goal_score, 3),
        'goal_order': best_goal_idx,
        'command': task.get('command', ''),
        'enabled': bool(task.get('enabled', True)),
        'change_type': change_type,
        'execution_mode': task.get('execution_mode', 'legacy'),
        'dependencies': deps,
        'blocked_by': blocked_by,
        'status': status,
        'reason': reason,
        'policy_state': policy_state,
        'kernel_managed': kernel_managed,
        'expected_value': expected_value,
        'failure_cost': failure_cost,
        'consecutive_failures': consecutive_failures,
        'target_paths': task.get('target_paths', []),
        'verification_plan': task.get('verification_plan', []),
        'debate_required': bool(debate_required),
        'debate_status': debate_status,
        'debate_id': debate_id,
        'debate_round': debate_round,
        'debate_deadline': debate_deadline,
        'verdict': verdict,
    })

status_rank = {'eligible': 0, 'debate_pending': 1, 'debate_collecting': 2, 'debate_judging': 3, 'revise_required': 4, 'cooldown': 5, 'blocked': 6, 'quarantined': 7, 'rejected': 8, 'escalated': 9, 'disabled': 10}
nodes.sort(key=lambda row: (row['goal_order'], status_rank.get(row['status'], 99), -row['effective_priority'], row['id']))
payload = {'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'), 'policy_version': policy.get('generated_at', ''), 'nodes': nodes}
outfile.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
PY2
