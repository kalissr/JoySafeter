#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

BENCHMARK="$WS/memory/evals/benchmark-latest.json"
CORE_HISTORY="$WS/memory/runtime/core-change-history.json"
REPORT_STATE="$WS/memory/runtime/report-delivery-state.json"
KERNEL_SCAN="$WS/memory/runtime/kernel-scan-latest.json"
KERNEL_EXPERIMENTS="$WS/memory/runtime/kernel-experiments.json"
DEBATE_SCOREBOARD="$WS/memory/runtime/debate-scoreboard.json"
DEBATE_STATE="$WS/memory/runtime/debate-state.json"
OUTFILE="$WS/memory/evals/meta-eval-latest.json"
SCOREBOARD="$WS/memory/runtime/meta-scoreboard.json"

( python3 - "$BENCHMARK" "$CORE_HISTORY" "$REPORT_STATE" "$KERNEL_SCAN" "$KERNEL_EXPERIMENTS" "$DEBATE_SCOREBOARD" "$DEBATE_STATE" "$OUTFILE" "$SCOREBOARD" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

benchmark = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'metrics': {}}
core_history = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'items': []}
report_state = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'deliveries': {}}
kernel_scan = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {'metrics': {}, 'health': {}}
kernel_experiments = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'latest_window': {}}
debate_score = json.loads(Path(sys.argv[6]).read_text(encoding='utf-8')) if Path(sys.argv[6]).exists() else {'counts': {}, 'role_stats': {}}
debate_state = json.loads(Path(sys.argv[7]).read_text(encoding='utf-8')) if Path(sys.argv[7]).exists() else {'active': {}, 'history': {}}
outfile = Path(sys.argv[8])
scoreboard_path = Path(sys.argv[9])
scoreboard = json.loads(scoreboard_path.read_text(encoding='utf-8')) if scoreboard_path.exists() else {'generated_at': '', 'history': []}
metrics = benchmark.get('metrics', {})
latest_window = kernel_experiments.get('latest_window', {})

def clamp(v):
    return max(0.0, min(float(v), 1.0))

def safe_float(value, default=0.0):
    try:
        return float(value)
    except Exception:
        return default

decision_hit = clamp(metrics.get('decision_hit_rate', 0.0))
proposal_success = clamp(metrics.get('proposal_to_success_rate', 0.0))
core_survival = clamp(metrics.get('core_change_survival_rate', 0.0))
artifact_health = 1.0 - clamp(metrics.get('artifact_inflation_rate', 1.0))
repeat_failure_health = 1.0 - clamp(metrics.get('repeat_failure_rate', 1.0))
noise_health = 1.0 - clamp(metrics.get('noise_report_rate', 1.0))
ab_win = clamp(metrics.get('ab_win_rate', 0.0))
rollback_health = 1.0 - clamp(metrics.get('rollback_after_core_change', 1.0))
experiment_health = clamp(metrics.get('decision_experiment_score', 0.5))
latency_ms = safe_float(kernel_scan.get('metrics', {}).get('message_latency_ms', 5000.0), 5000.0)
kernel_message_latency_health = max(0.0, min(1.0, 1.0 - (latency_ms / 5000.0)))
kernel_deadlock_health = clamp(kernel_scan.get('health', {}).get('deadlock_health', 0.0))
kernel_recovery_health = clamp(kernel_scan.get('health', {}).get('recovery_health', 0.0))
spent_usd = safe_float(kernel_scan.get('metrics', {}).get('spent_usd_today', 0.0), 0.0)
token_efficiency_health = max(0.0, min(1.0, 1.0 - (spent_usd / 10.0)))
execution_efficiency_health = clamp((kernel_message_latency_health + kernel_deadlock_health) / 2.0)

counts = debate_score.get('counts', {})
role_stats = debate_score.get('role_stats', {})
debate_opened = max(int(counts.get('opened', 0)), 1)
debate_judged = max(int(counts.get('judged', 0)), 1)
debate_archived = max(int(counts.get('archived', 0)), 0)
approved_total = int(counts.get('approved', 0)) + int(counts.get('fast_approved', 0))
executed_success = int(counts.get('executed_success_after_approval', 0))
high_risk_cases = max(int(counts.get('high_risk_cases', 0)), 1)
high_risk_catches = int(counts.get('high_risk_catches', 0))
false_veto_count = int(counts.get('false_veto_count', 0))
debate_coverage_rate = clamp((len(debate_state.get('history', {})) + len(debate_state.get('active', {}))) / max(debate_opened, 1))
debate_revision_rate = clamp(int(counts.get('revised', 0)) / debate_judged)
debate_false_veto_rate = clamp(false_veto_count / max(int(counts.get('rejected', 0)) + int(counts.get('escalated', 0)), 1))
debate_risk_catch_rate = clamp(high_risk_catches / high_risk_cases)
verdict_to_success_rate = clamp(executed_success / max(approved_total, 1)) if approved_total else 1.0
argument_adoption_rate_by_role = {}
for role, row in role_stats.items():
    arguments = max(int(row.get('arguments', 0)), 1)
    argument_adoption_rate_by_role[role] = round(int(row.get('adopted', 0)) / arguments, 4)
adoption_average = sum(argument_adoption_rate_by_role.values()) / max(len(argument_adoption_rate_by_role), 1)

baseline_metrics = latest_window.get('baseline_metrics', {})
challenger_metrics = latest_window.get('challenger_metrics', {})
challenger_win = 1.0 if latest_window.get('comparison', {}).get('winner') == 'challenger' else 0.0
comparison_health = 1.0 if not latest_window.get('comparison', {}).get('forced_fail', False) else 0.0
core_count = len(core_history.get('items', []))
report_deliveries = report_state.get('deliveries', {})

overall = round(
    decision_hit * 0.1 +
    proposal_success * 0.1 +
    core_survival * 0.1 +
    artifact_health * 0.05 +
    repeat_failure_health * 0.06 +
    noise_health * 0.06 +
    ab_win * 0.04 +
    rollback_health * 0.05 +
    experiment_health * 0.04 +
    kernel_message_latency_health * 0.06 +
    kernel_deadlock_health * 0.06 +
    kernel_recovery_health * 0.05 +
    token_efficiency_health * 0.04 +
    execution_efficiency_health * 0.03 +
    debate_coverage_rate * 0.06 +
    (1.0 - debate_revision_rate) * 0.03 +
    (1.0 - debate_false_veto_rate) * 0.03 +
    debate_risk_catch_rate * 0.04 +
    verdict_to_success_rate * 0.03 +
    adoption_average * 0.04 +
    challenger_win * 0.01 +
    comparison_health * 0.01,
    4,
)

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'metrics': {
        'decision_hit_rate': round(decision_hit, 4),
        'proposal_to_success_rate': round(proposal_success, 4),
        'core_change_survival_rate': round(core_survival, 4),
        'artifact_health': round(artifact_health, 4),
        'repeat_failure_health': round(repeat_failure_health, 4),
        'noise_report_health': round(noise_health, 4),
        'ab_win_rate': round(ab_win, 4),
        'rollback_health': round(rollback_health, 4),
        'experiment_health': round(experiment_health, 4),
        'kernel_message_latency_health': round(kernel_message_latency_health, 4),
        'kernel_deadlock_health': round(kernel_deadlock_health, 4),
        'kernel_recovery_health': round(kernel_recovery_health, 4),
        'token_efficiency_health': round(token_efficiency_health, 4),
        'execution_efficiency_health': round(execution_efficiency_health, 4),
        'debate_coverage_rate': round(debate_coverage_rate, 4),
        'debate_revision_rate': round(debate_revision_rate, 4),
        'debate_false_veto_rate': round(debate_false_veto_rate, 4),
        'debate_risk_catch_rate': round(debate_risk_catch_rate, 4),
        'verdict_to_success_rate': round(verdict_to_success_rate, 4),
        'overall_score': overall,
    },
    'argument_adoption_rate_by_role': argument_adoption_rate_by_role,
    'baseline_metrics': baseline_metrics,
    'challenger_metrics': challenger_metrics,
    'scope': {
        'core_change_count': core_count,
        'report_channels': list(report_deliveries.keys()),
        'latest_kernel_window': latest_window.get('id', ''),
        'debate_opened': int(counts.get('opened', 0)),
        'debate_archived': debate_archived,
    }
}
outfile.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
scoreboard['generated_at'] = payload['generated_at']
scoreboard['latest'] = payload['metrics']
scoreboard.setdefault('history', []).append(payload['metrics'] | {'generated_at': payload['generated_at']})
scoreboard_path.write_text(json.dumps(scoreboard, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
raise SystemExit(0 if overall >= 0.55 else 1)
PY2
) || true
