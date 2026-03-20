#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

QUEUE="$WS/memory/runtime/change-queue.json"
STATE="$WS/memory/runtime/task-state.json"
REGISTRY="$WS/memory/runtime/task-registry.json"
DISTILLED="$WS/memory/innovation/distilled-$(today_utc).json"
REGRESSION="$WS/memory/evals/regression-latest.json"
CORE_HISTORY="$WS/memory/runtime/core-change-history.json"
REPORT_STATE="$WS/memory/runtime/report-delivery-state.json"
EXPERIMENTS="$WS/memory/runtime/decision-experiments.json"
DECISION_LOG="$WS/memory/runtime/decision-log.jsonl"
OUTFILE="$WS/memory/evals/benchmark-latest.json"

python3 - "$QUEUE" "$STATE" "$REGISTRY" "$DISTILLED" "$REGRESSION" "$CORE_HISTORY" "$REPORT_STATE" "$EXPERIMENTS" "$DECISION_LOG" "$OUTFILE" "$WS" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

queue = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'items': []}
state = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'tasks': {}}
registry = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'tasks': []}
distilled = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {'items': []}
regression = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'results': [], 'failures': 0}
core_history = json.loads(Path(sys.argv[6]).read_text(encoding='utf-8')) if Path(sys.argv[6]).exists() else {'items': []}
report_state = json.loads(Path(sys.argv[7]).read_text(encoding='utf-8')) if Path(sys.argv[7]).exists() else {'deliveries': {}}
experiments = json.loads(Path(sys.argv[8]).read_text(encoding='utf-8')) if Path(sys.argv[8]).exists() else {}
decision_log_path = Path(sys.argv[9])
outfile = Path(sys.argv[10])
ws = Path(sys.argv[11])

nextgen_ids = {task['id'] for task in registry.get('tasks', []) if task.get('execution_mode') == 'nextgen'}
kernel_managed_ids = {task['id'] for task in registry.get('tasks', []) if task.get('kernel_managed')}
reg_results = regression.get('results', [])
reg_success = sum(1 for item in reg_results if item.get('ok'))
reg_total = len(reg_results)
reg_rate = reg_success / reg_total if reg_total else 1.0
executed = [item for item in queue.get('items', []) if item.get('status') in {'executed', 'promoted'}]
failed = [item for item in queue.get('items', []) if item.get('status') == 'failed']
change_rate = len(executed) / max(len(executed) + len(failed), 1)
managed_states = {k: v for k, v in state.get('tasks', {}).items() if k in nextgen_ids}
managed_attempted = [v for v in managed_states.values() if v.get('status') in {'ok', 'promoted', 'failed'}]
managed_success = sum(1 for v in managed_attempted if v.get('status') in {'ok', 'promoted'})
managed_rate = managed_success / len(managed_attempted) if managed_attempted else 1.0
task_success_rate = round((reg_rate * 0.5) + (change_rate * 0.3) + (managed_rate * 0.2), 4)
mean_repair_time = 300.0 if executed else 600.0 if reg_total else 900.0

distilled_items = distilled.get('items', [])
high_signal = [item for item in distilled_items if item.get('proposed_skill') or item.get('evidence')]
discovery_effectiveness = round(min(len(high_signal) / 5.0, 1.0), 4)
skill_hit_rate = round(min(sum(1 for item in distilled_items if item.get('proposed_skill')) / max(len(distilled_items), 1), 1.0), 4)
false_fix_rate = round(len(failed) / max(len(executed) + len(failed), 1), 4)
rollback_rate = 0.0

now = dt.datetime.now(dt.timezone.utc)
research_dirs = ['memory/scans', 'memory/audit', 'memory/recon', 'memory/assets', 'memory/auth']
newest_research_age_hours = 999.0
total_research_files_7d = 0
total_research_files_all = 0
for rdir in research_dirs:
    dirpath = ws / rdir
    if not dirpath.exists():
        continue
    for f in dirpath.rglob('*'):
        if not f.is_file() or f.name.startswith('.'):
            continue
        total_research_files_all += 1
        mtime = dt.datetime.fromtimestamp(f.stat().st_mtime, tz=dt.timezone.utc)
        age_hours = (now - mtime).total_seconds() / 3600.0
        newest_research_age_hours = min(newest_research_age_hours, age_hours)
        if age_hours < 168:
            total_research_files_7d += 1
if newest_research_age_hours <= 24:
    research_freshness = 1.0
elif newest_research_age_hours <= 48:
    research_freshness = 0.7
elif newest_research_age_hours <= 72:
    research_freshness = 0.4
elif newest_research_age_hours <= 168:
    research_freshness = 0.2
else:
    research_freshness = 0.0
research_freshness = round(research_freshness, 4)
research_volume = round(min(total_research_files_7d / 5.0, 1.0), 4)

learning_dir = ws / 'memory' / 'learning'
deep_extract_quality = 0.0
for date_str in [now.strftime('%Y-%m-%d'), (now - dt.timedelta(days=1)).strftime('%Y-%m-%d')]:
    lfile = learning_dir / f'{date_str}.md'
    if lfile.exists():
        content = lfile.read_text(encoding='utf-8', errors='ignore')
        placeholders = content.count('建议围绕标题、摘要和原文进一步提炼') + content.count('待深度提炼')
        total_entries = content.count('## 条目')
        if total_entries > 0:
            deep_extract_quality = max(deep_extract_quality, round(max(0.0, 1.0 - placeholders / total_entries), 4))
        break

kernel_items = [item for item in core_history.get('items', []) if item.get('change_id')]
proposal_to_success_rate = round((sum(1 for item in kernel_items if item.get('status') in {'promoted', 'stable', 'applied'}) / len(kernel_items)) if kernel_items else 0.5, 4)
core_change_survival_rate = round((sum(1 for item in kernel_items if item.get('status') not in {'rolled_back', 'rejected'}) / len(kernel_items)) if kernel_items else 0.5, 4)
rollback_after_core_change = round((sum(1 for item in kernel_items if item.get('status') == 'rolled_back') / len(kernel_items)) if kernel_items else 0.0, 4)
managed_kernel_states = [state.get('tasks', {}).get(task_id, {}) for task_id in kernel_managed_ids]
decision_entries = []
if decision_log_path.exists():
    for line in decision_log_path.read_text(encoding='utf-8', errors='ignore').splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        decision_entries.append(row)
recent_entries = [row for row in decision_entries if row.get('source', 'auto') == 'auto'][-20:]
entry_scores = []
regret_scores = []
top1_hits = 0
top3_hits = 0
for row in recent_entries:
    rank = int(row.get('selected_rank', 0) or 0)
    result = row.get('result', 'failed')
    candidate_count = max(int(row.get('candidate_count', len(row.get('top_candidates', [])) or 1)), 1)
    if result != 'ok' or rank <= 0:
        entry_scores.append(0.0)
        regret_scores.append(1.0)
        continue
    if rank == 1:
        top1_hits += 1
    if rank <= 3:
        top3_hits += 1
    if rank <= 1:
        entry_scores.append(1.0)
    elif rank <= 3:
        entry_scores.append(0.6)
    else:
        entry_scores.append(0.25)
    regret_scores.append(min((rank - 1) / candidate_count, 1.0))
decision_hit_rate = round(sum(entry_scores) / len(entry_scores), 4) if entry_scores else 0.5
decision_top1_hit_rate = round(top1_hits / len(recent_entries), 4) if recent_entries else 0.5
decision_top3_hit_rate = round(top3_hits / len(recent_entries), 4) if recent_entries else 0.5
decision_regret_score = round(1.0 - (sum(regret_scores) / len(regret_scores)), 4) if regret_scores else 0.5
repeat_failure_rate = round(sum(1 for item in state.get('tasks', {}).values() if int(item.get('consecutive_failures', 0)) >= 2) / max(len(state.get('tasks', {})), 1), 4)
artifact_count = sum(len(list(ws.glob(pattern))) for pattern in ['skills/generated/*.md', 'skills/promoted/*.md', 'scripts/promoted/*.sh', 'memory/innovation/*.md'])
meaningful_changes = len([item for item in executed if item.get('change_type') != 'script' or 'render-autonomy-status' not in item.get('command', '')])
artifact_inflation_rate = round(min(max((artifact_count - meaningful_changes) / max(artifact_count + meaningful_changes, 1), 0.0), 1.0), 4)
deliveries = report_state.get('deliveries', {})
daily = deliveries.get('daily_report', {})
alerts = deliveries.get('alerts', {})

def delivery_penalty(bucket):
    status = bucket.get('last_delivery_status', 'unknown')
    delivered = bool(bucket.get('last_delivered', False))
    retry_count = int(bucket.get('retry_count', 0) or 0)
    run_status = bucket.get('last_run_status', 'unknown')
    if delivered or status in {'delivered', 'disabled', 'not-requested'}:
        return min(retry_count * 0.05, 0.15)
    if run_status in {'error', 'failed'}:
        return 1.0
    if retry_count >= 2:
        return 0.8
    if retry_count == 1:
        return 0.5
    return 0.35

noise_penalties = [delivery_penalty(bucket) for bucket in (daily, alerts)]
noise_report_rate = round(sum(noise_penalties) / max(len(noise_penalties), 1), 4)
ab_win_rate = round((sum(1 for item in kernel_items if float(item.get('after_score', item.get('before_score', 0.0))) >= float(item.get('before_score', 0.0))) / len(kernel_items)) if kernel_items else 0.5, 4)
latest_experiment = experiments.get('latest_snapshot', {})
decision_experiment_score = round(float(latest_experiment.get('experiment_score', 0.5)), 4)
decision_variant_switch_count = len(experiments.get('switches', []))

payload = {
  'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
  'metrics': {
    'task_success_rate': task_success_rate,
    'mean_repair_time': mean_repair_time,
    'discovery_effectiveness': discovery_effectiveness,
    'false_fix_rate': false_fix_rate,
    'skill_hit_rate': skill_hit_rate,
    'rollback_rate': rollback_rate,
    'research_freshness': research_freshness,
    'research_volume_7d': research_volume,
    'deep_extract_quality': deep_extract_quality,
    'decision_hit_rate': decision_hit_rate,
    'proposal_to_success_rate': proposal_to_success_rate,
    'core_change_survival_rate': core_change_survival_rate,
    'artifact_inflation_rate': artifact_inflation_rate,
    'repeat_failure_rate': repeat_failure_rate,
    'noise_report_rate': noise_report_rate,
    'ab_win_rate': ab_win_rate,
    'rollback_after_core_change': rollback_after_core_change,
    'decision_experiment_score': decision_experiment_score,
    'decision_top1_hit_rate': decision_top1_hit_rate,
    'decision_top3_hit_rate': decision_top3_hit_rate,
    'decision_regret_score': decision_regret_score,
  },
  'scope': {
    'nextgen_task_count': len(nextgen_ids),
    'managed_attempted_count': len(managed_attempted),
    'executed_change_count': len(executed),
    'failed_change_count': len(failed),
    'regression_case_count': reg_total,
    'newest_research_age_hours': round(newest_research_age_hours, 1),
    'research_files_7d': total_research_files_7d,
    'research_files_all': total_research_files_all,
    'kernel_change_count': len(kernel_items),
    'artifact_count': artifact_count,
    'decision_variant_switch_count': decision_variant_switch_count,
    'active_variant': experiments.get('active_variant', 'baseline'),
    'experiment_cycle': experiments.get('cycle', 1),
    'decision_log_entries': len(recent_entries),
  }
}
outfile.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
PY2
