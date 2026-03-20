#!/usr/bin/env bash
set -euo pipefail

WS="${OPENCLAW_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

RISK="$WS/memory/runtime/risk-matrix.json"
EVAL="$WS/memory/evals/latest.json"
META_EVAL="$WS/memory/evals/meta-eval-latest.json"
STATE="$WS/memory/runtime/release-state.json"
QUEUE="$WS/memory/runtime/change-queue.json"
HISTORY="$WS/memory/runtime/core-change-history.json"
TASK_STATE="$WS/memory/runtime/task-state.json"
CONTROL_HEALTH="$WS/memory/runtime/control-plane-health.json"
KERNEL_EXPERIMENTS="$WS/memory/runtime/kernel-experiments.json"
HOT_SWAP="$WS/memory/runtime/hot-swap-state.json"
KERNEL_STATE="$WS/memory/runtime/kernel-state.json"
DEBATE_STATE="$WS/memory/runtime/debate-state.json"
PAYLOAD_CONTEXT_JSON="${OPENCLAW_PAYLOAD_CONTEXT_JSON:-$WS/memory/runtime/payload-task-context-latest.json}"
PAYLOAD_CONTEXT_FILE="${OPENCLAW_PAYLOAD_CONTEXT_FILE:-$WS/memory/runtime/payload-task-context-latest.md}"

python3 - "$RISK" "$EVAL" "$META_EVAL" "$STATE" "$QUEUE" "$HISTORY" "$TASK_STATE" "$CONTROL_HEALTH" "$KERNEL_EXPERIMENTS" "$HOT_SWAP" "$KERNEL_STATE" "$DEBATE_STATE" "$PAYLOAD_CONTEXT_JSON" "$PAYLOAD_CONTEXT_FILE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

risk = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'promotion_thresholds': {}}
eval_data = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'metrics': {'overall_score': 0.0}, 'layers': {'regression': 0.0}}
meta_eval = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'metrics': {'overall_score': 0.0, 'noise_report_health': 1.0}}
state_path = Path(sys.argv[4]); state = json.loads(state_path.read_text(encoding='utf-8')) if state_path.exists() else {}
queue_path = Path(sys.argv[5]); queue = json.loads(queue_path.read_text(encoding='utf-8')) if queue_path.exists() else {'items': []}
history_path = Path(sys.argv[6]); history = json.loads(history_path.read_text(encoding='utf-8')) if history_path.exists() else {'items': []}
task_state_path = Path(sys.argv[7]); task_state = json.loads(task_state_path.read_text(encoding='utf-8')) if task_state_path.exists() else {'generated_at': '', 'tasks': {}}
control_health = json.loads(Path(sys.argv[8]).read_text(encoding='utf-8')) if Path(sys.argv[8]).exists() else {'status': 'unknown', 'queue': {'stalled': False}, 'blockers': []}
kernel_experiments = json.loads(Path(sys.argv[9]).read_text(encoding='utf-8')) if Path(sys.argv[9]).exists() else {}
hot_swap_path = Path(sys.argv[10]); hot_swap = json.loads(hot_swap_path.read_text(encoding='utf-8')) if hot_swap_path.exists() else {}
kernel_state_path = Path(sys.argv[11]); kernel_state = json.loads(kernel_state_path.read_text(encoding='utf-8')) if kernel_state_path.exists() else {}
debate_state = json.loads(Path(sys.argv[12]).read_text(encoding='utf-8')) if Path(sys.argv[12]).exists() else {'active': {}, 'history': {}}
payload_context_path = Path(sys.argv[13]); payload_context_file = sys.argv[14]
payload_context = json.loads(payload_context_path.read_text(encoding='utf-8')) if payload_context_path.exists() else {'results': [], 'category_distribution': {}, 'selection': {}}

threshold = float(risk.get('promotion_thresholds', {}).get('minimum_eval_score', 0.7))
meta_threshold = float(risk.get('promotion_thresholds', {}).get('minimum_meta_eval_score', 0.55))
max_failures = int(risk.get('promotion_thresholds', {}).get('max_regression_failures', 0))
max_noise = float(risk.get('promotion_thresholds', {}).get('max_noise_report_rate', 0.45))
overall = float(eval_data.get('metrics', {}).get('overall_score', 0.0))
meta_overall = float(meta_eval.get('metrics', {}).get('overall_score', 0.0))
noise_rate = 1.0 - float(meta_eval.get('metrics', {}).get('noise_report_health', 1.0))
regression = 0 if float(eval_data.get('layers', {}).get('regression', 0.0)) == 1.0 else 1
executed = [item for item in queue.get('items', []) if item.get('status') == 'executed']
promoted_id = ''
status = 'frozen'
reason = 'evaluation below threshold'
control_status = control_health.get('status', 'unknown')
queue_stalled = bool(control_health.get('queue', {}).get('stalled', False))
control_reason = '; '.join(control_health.get('blockers', [])[:3]).strip()
latest_window = kernel_experiments.get('latest_window', {})
streaks = kernel_experiments.get('streaks', {})
required_wins = int(kernel_experiments.get('required_consecutive_wins', hot_swap.get('required_consecutive_wins', 3)))
kernel_release_status = 'idle'
active_debates = debate_state.get('active', {})
blocking_debates = [row for row in active_debates.values() if row.get('status') in {'rejected', 'escalated'} or row.get('verdict') in {'reject', 'escalate'}]
debate_summary = {
    'active_count': len(active_debates),
    'blocking_count': len(blocking_debates),
    'approved_count': sum(1 for row in active_debates.values() if row.get('verdict') in {'approve', 'fast_approve'}),
}

if control_status == 'failed':
    status = 'frozen'
    reason = f'control plane unhealthy: {control_reason or "critical script self-check failed"}'
elif queue_stalled:
    status = 'frozen'
    reason = f'queue progress stalled: {control_reason or "queued changes are not advancing"}'
elif blocking_debates:
    status = 'frozen'
    reason = f'debate blockers present: {len(blocking_debates)} active blockers'
elif regression <= max_failures and overall >= threshold and meta_overall >= meta_threshold and noise_rate <= max_noise:
    status = 'ready'
    reason = 'evaluation, debate and regression checks passed'
    if executed:
        executed[-1]['status'] = 'promoted'
        promoted_id = executed[-1].get('id', '')
        for hist in history.get('items', []):
            if hist.get('change_id') == promoted_id and hist.get('status') == 'applied':
                hist['status'] = 'promoted'
                hist['after_score'] = overall
else:
    for item in executed:
        if item.get('kernel_change_type'):
            item['status'] = 'rolled_back'
        else:
            item['status'] = 'rejected'

if hot_swap.get('requested'):
    challenger_streak = int(streaks.get('challenger', 0))
    if status == 'ready' and challenger_streak >= required_wins and latest_window.get('comparison', {}).get('winner') == 'challenger':
        kernel_release_status = 'hot_swap_ready'
        hot_swap['status'] = 'approved'
    else:
        kernel_release_status = 'hot_swap_blocked'
        hot_swap['status'] = 'blocked'

generated_at = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
context_results = payload_context.get('results', [])
context_categories = payload_context.get('category_distribution', {})
marketplace_recommendations = payload_context.get('marketplace_recommendations', []) or []
recommended_plugins = [item.get('plugin_name', '') for item in marketplace_recommendations if item.get('plugin_name')]
payload = {
    'generated_at': generated_at,
    'status': status,
    'reason': reason,
    'last_eval_score': overall,
    'last_meta_eval_score': meta_overall,
    'last_release_type': 'capability' if promoted_id else 'none',
    'consecutive_score_drops': state.get('consecutive_score_drops', 0),
    'last_promoted_change_id': promoted_id,
    'kernel_release_status': kernel_release_status,
    'kernel_required_wins': required_wins,
    'kernel_challenger_streak': int(streaks.get('challenger', 0)),
    'kernel_candidate_workspace': hot_swap.get('candidate_workspace', ''),
    'payload_context_used': payload_context_path.exists(),
    'payload_context_file': payload_context_file if payload_context_file else str(payload_context_path),
    'payload_context_json': str(payload_context_path),
    'payload_context_entry_count': len(context_results),
    'payload_context_categories': context_categories,
    'payload_context_query': payload_context.get('selection', {}).get('query', ''),
    'payload_context_marketplace_recommendations': marketplace_recommendations,
    'payload_context_recommended_plugins': recommended_plugins,
    'debate_summary': debate_summary,
}
queue['generated_at'] = generated_at
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
history['generated_at'] = generated_at
history_path.write_text(json.dumps(history, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

task_state['generated_at'] = generated_at
release_entry = task_state.setdefault('tasks', {}).setdefault('release-gate-nextgen', {})
release_entry['status'] = 'ok' if status == 'ready' else 'failed'
release_entry['execution_mode'] = 'nextgen'
release_entry['last_run_at'] = generated_at
release_entry['last_reason'] = reason
if status == 'ready':
    release_entry['last_success_at'] = generated_at
    release_entry['consecutive_failures'] = 0
else:
    release_entry['consecutive_failures'] = int(release_entry.get('consecutive_failures', 0)) + 1
if promoted_id:
    promoted_entry = task_state.setdefault('tasks', {}).setdefault('execute-change-queue', {})
    promoted_entry['last_promoted_change_id'] = promoted_id
    promoted_entry['status'] = 'promoted'
    promoted_entry['last_success_at'] = generated_at
    promoted_entry['last_run_at'] = generated_at

task_state_path.write_text(json.dumps(task_state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
state_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
hot_swap['generated_at'] = generated_at
hot_swap_path.write_text(json.dumps(hot_swap, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
kernel_state['generated_at'] = generated_at
kernel_state_path.write_text(json.dumps(kernel_state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
raise SystemExit(0 if status == 'ready' else 1)
PY2
