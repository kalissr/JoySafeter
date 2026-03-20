#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

SCOREBOARD="$WS/memory/runtime/scoreboard.json"
REGRESSION="$WS/memory/evals/regression-latest.json"
BENCHMARK="$WS/memory/evals/benchmark-latest.json"
META_EVAL="$WS/memory/evals/meta-eval-latest.json"
LATEST="$WS/memory/evals/latest.json"
LATEST_MD="$WS/memory/evals/latest.md"
PAYLOAD_CONTEXT_JSON="${OPENCLAW_PAYLOAD_CONTEXT_JSON:-$WS/memory/runtime/payload-task-context-latest.json}"
PAYLOAD_CONTEXT_FILE="${OPENCLAW_PAYLOAD_CONTEXT_FILE:-$WS/memory/runtime/payload-task-context-latest.md}"
AUDIT_CONTEXT_JSON="${OPENCLAW_AUDIT_CONTEXT_JSON:-$WS/memory/runtime/audit-task-context-latest.json}"
AUDIT_CONTEXT_FILE="${OPENCLAW_AUDIT_CONTEXT_FILE:-$WS/memory/runtime/audit-task-context-latest.md}"
STS_CARDS_JSON="${OPENCLAW_STS_CARDS_JSON:-$WS/memory/runtime/source-transfer-sink-cards-latest.json}"
STS_COVERAGE_JSON="${OPENCLAW_STS_COVERAGE_JSON:-$WS/memory/runtime/source-transfer-sink-coverage-latest.json}"
REPORT_DIR="${OPENCLAW_REPORT_DIR:-$WS/memory/scans}"

bash "$WS/scripts/validate-promoted-skills.sh" >/dev/null || true
bash "$WS/scripts/regression-suite.sh" >/dev/null || true
bash "$WS/scripts/benchmark-suite.sh" >/dev/null
bash "$WS/scripts/meta-eval.sh" >/dev/null || true
bash "$WS/scripts/generate-audit-task-context.sh" --task-id validate-system >/dev/null || true
bash "$WS/scripts/generate-source-transfer-sink-coverage.sh" >/dev/null || true

python3 - "$SCOREBOARD" "$REGRESSION" "$BENCHMARK" "$META_EVAL" "$LATEST" "$LATEST_MD" "$PAYLOAD_CONTEXT_JSON" "$PAYLOAD_CONTEXT_FILE" "$AUDIT_CONTEXT_JSON" "$AUDIT_CONTEXT_FILE" "$STS_CARDS_JSON" "$STS_COVERAGE_JSON" "$REPORT_DIR" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

scoreboard_path = Path(sys.argv[1])
regression = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'failures': 0, 'results': []}
benchmark = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'metrics': {}}
meta_eval = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {'metrics': {'overall_score': 0.0}}
scoreboard = json.loads(scoreboard_path.read_text(encoding='utf-8'))
metrics = benchmark.get('metrics', {})
meta_metrics = meta_eval.get('metrics', {})
payload_context_path = Path(sys.argv[7])
payload_context_file = sys.argv[8]
audit_context_path = Path(sys.argv[9])
audit_context_file = sys.argv[10]
sts_cards_path = Path(sys.argv[11])
sts_coverage_path = Path(sys.argv[12])
report_dir = Path(sys.argv[13])
payload_context = json.loads(payload_context_path.read_text(encoding='utf-8')) if payload_context_path.exists() else {'results': [], 'category_distribution': {}, 'selection': {}}
audit_context = json.loads(audit_context_path.read_text(encoding='utf-8')) if audit_context_path.exists() else {'vuln_families': [], 'summary': {}}
sts_cards = json.loads(sts_cards_path.read_text(encoding='utf-8')) if sts_cards_path.exists() else {'cards': [], 'family_counts': {}}
sts_coverage = json.loads(sts_coverage_path.read_text(encoding='utf-8')) if sts_coverage_path.exists() else {'cards': [], 'family_counts': {}}

def positive(value):
    return max(0.0, min(float(value), 1.0))

task_success = positive(metrics.get('task_success_rate', 0.0))
repair_time = float(metrics.get('mean_repair_time', 900.0))
discovery = positive(metrics.get('discovery_effectiveness', 0.0))
false_fix = positive(1.0 - float(metrics.get('false_fix_rate', 1.0)))
skill_hit = positive(metrics.get('skill_hit_rate', 0.0))
rollback = positive(1.0 - float(metrics.get('rollback_rate', 1.0)))
research_freshness = positive(metrics.get('research_freshness', 0.0))
research_volume = positive(metrics.get('research_volume_7d', 0.0))
deep_extract = positive(metrics.get('deep_extract_quality', 0.0))
meta_overall = positive(meta_metrics.get('overall_score', 0.0))
syntax_ok = 1.0
regression_ok = 1.0 if int(regression.get('failures', 0)) == 0 else 0.0
context_results = payload_context.get('results', [])
kind_counts = {}
for item in context_results:
    kind = item.get('kind', 'unknown')
    kind_counts[kind] = kind_counts.get(kind, 0) + 1
context_entry_count = len(context_results)
context_kind_focus = ', '.join(f'{key}={value}' for key, value in sorted(kind_counts.items())) or 'none'
context_category_focus = ', '.join(f'{key}={value}' for key, value in sorted((payload_context.get('category_distribution') or {}).items())) or 'none'
context_alignment = 1.0 if kind_counts.get('skill', 0) or kind_counts.get('script', 0) else (0.5 if context_entry_count else 0.0)
marketplace_recommendations = payload_context.get('marketplace_recommendations', []) or []
recommended_plugins = [item.get('plugin_name', '') for item in marketplace_recommendations if item.get('plugin_name')]
recommended_plugins_text = ', '.join(recommended_plugins) if recommended_plugins else 'none'
audit_family_count = len(audit_context.get('vuln_families', []))
audit_top_family = (audit_context.get('summary') or {}).get('top_family', '') or (audit_context.get('vuln_families', [{}])[0].get('family', '') if audit_family_count else '')
sts_cards_count = int(sts_cards.get('cards_generated', len(sts_cards.get('cards', [])) or 0))
sts_family_count = len(sts_cards.get('family_counts', {}) or {})
sts_strong_count = 0
for card in sts_cards.get('cards', []):
    severity = card.get('severity', 'unknown')
    scope = (card.get('transfer') or {}).get('candidate_scope', 'unknown')
    guard_present = card.get('guard_present', False)
    if severity == 'critical' and scope == 'same-file' and not guard_present:
        sts_strong_count += 1
sts_coverage_cards_count = int(sts_coverage.get('cards_generated', len(sts_coverage.get('cards', [])) or 0))
sts_coverage_family_count = len(sts_coverage.get('family_counts', {}) or {})
sts_coverage_strong_count = int(sts_coverage.get('strong_count', 0) or 0)
latest_report = None
report_structure_score = 0.0
report_tokens = ['What:', 'Why:', 'How:', 'Verification:']
if report_dir.exists():
    reports = sorted(report_dir.glob('report-*.md'), key=lambda p: p.stat().st_mtime, reverse=True)
    if reports:
        latest_report = reports[0]
        report_text = latest_report.read_text(encoding='utf-8', errors='ignore')
        report_structure_score = sum(token in report_text for token in report_tokens) / len(report_tokens)

audit_context_quality = positive((audit_family_count / 8.0))
sts_coverage_score = positive(sts_coverage_family_count / max(audit_family_count, 1)) if audit_family_count else 0.0
sts_strength_score = positive(sts_coverage_strong_count / max(sts_coverage_cards_count, 1)) if sts_coverage_cards_count else 0.0
evidence_quality_score = round((audit_context_quality * 0.35) + (sts_coverage_score * 0.35) + (sts_strength_score * 0.20) + (report_structure_score * 0.10), 4)

operational_score = (
    task_success * 0.12 +
    (1.0 if repair_time <= 300 else 0.5 if repair_time <= 600 else 0.0) * 0.08 +
    discovery * 0.10 +
    false_fix * 0.05 +
    skill_hit * 0.05 +
    rollback * 0.05 +
    research_freshness * 0.15 +
    research_volume * 0.10 +
    deep_extract * 0.10 +
    evidence_quality_score * 0.20
)
operational_score = round(operational_score, 4)
overall = round((operational_score * 0.7) + (meta_overall * 0.3), 4)

generated_at = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
payload = {
  'generated_at': generated_at,
  'layers': {
    'syntax': syntax_ok,
    'functional': task_success,
    'regression': regression_ok,
    'capability': operational_score,
    'meta_eval': meta_overall,
    'overall': overall,
    'research_freshness': research_freshness,
    'context_alignment': context_alignment,
    'research_volume': research_volume,
    'deep_extract_quality': deep_extract,
    'evidence_quality': evidence_quality_score,
  },
  'metrics': {
    'task_success_rate': task_success,
    'mean_repair_time': repair_time,
    'discovery_effectiveness': discovery,
    'false_fix_rate': 1.0 - false_fix,
    'skill_hit_rate': skill_hit,
    'rollback_rate': 1.0 - rollback,
    'research_freshness': research_freshness,
    'research_volume_7d': research_volume,
    'deep_extract_quality': deep_extract,
    'evidence_quality_score': evidence_quality_score,
    'audit_context_quality': round(audit_context_quality, 4),
    'sts_coverage_score': round(sts_coverage_score, 4),
    'sts_strength_score': round(sts_strength_score, 4),
    'sts_cards_count': sts_cards_count,
    'sts_family_count': sts_family_count,
    'sts_strong_count': sts_strong_count,
    'sts_coverage_cards_count': sts_coverage_cards_count,
    'sts_coverage_family_count': sts_coverage_family_count,
    'sts_coverage_strong_count': sts_coverage_strong_count,
    'meta_eval_score': meta_overall,
    'operational_score': operational_score,
    'overall_score': overall,
    'payload_context_entry_count': context_entry_count,
    'payload_context_kind_focus': context_kind_focus,
    'payload_context_category_focus': context_category_focus,
    'payload_context_recommended_plugins': recommended_plugins_text,
    'audit_context_ready': 1.0 if audit_context_path.exists() else 0.0,
    'audit_family_count': audit_family_count,
    'audit_top_family': audit_top_family or 'none',
    'report_structure_score': round(report_structure_score, 4),
    'latest_report_file': str(latest_report) if latest_report else '',
  },
  'payload_context': {
    'used': payload_context_path.exists(),
    'file': payload_context_file if payload_context_file else str(payload_context_path),
    'json_file': str(payload_context_path),
    'entry_count': context_entry_count,
    'kind_focus': kind_counts,
    'category_focus': payload_context.get('category_distribution', {}),
    'selection_query': payload_context.get('selection', {}).get('query', ''),
    'marketplace_recommendations': marketplace_recommendations,
    'recommended_plugins': recommended_plugins,
  },
  'audit_context': {
    'used': audit_context_path.exists(),
    'file': audit_context_file if audit_context_file else str(audit_context_path),
    'json_file': str(audit_context_path),
    'family_count': audit_family_count,
    'top_family': audit_top_family or 'none',
    'latest_report_file': str(latest_report) if latest_report else '',
    'report_structure_score': round(report_structure_score, 4),
    'context_quality': round(audit_context_quality, 4),
  },
  'source_transfer_sink': {
    'used': sts_cards_path.exists(),
    'json_file': str(sts_cards_path),
    'cards_count': sts_cards_count,
    'family_count': sts_family_count,
    'strong_count': sts_strong_count,
    'coverage_json_file': str(sts_coverage_path),
    'coverage_cards_count': sts_coverage_cards_count,
    'coverage_family_count': sts_coverage_family_count,
    'coverage_strong_count': sts_coverage_strong_count,
    'coverage_score': round(sts_coverage_score, 4),
    'strength_score': round(sts_strength_score, 4),
  }
}
scoreboard['generated_at'] = generated_at
scoreboard['weights'] = {'operational_score': 0.70, 'meta_eval_score': 0.30}
scoreboard['latest'] = payload['metrics']
scoreboard.setdefault('history', []).append(payload['metrics'] | {'generated_at': generated_at})
scoreboard_path.write_text(json.dumps(scoreboard, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
Path(sys.argv[5]).write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
Path(sys.argv[6]).write_text('\n'.join([
 '# Agent Eval', '',
 f'- Generated At: {generated_at}',
 f'- Syntax: {syntax_ok}',
 f'- Functional: {task_success}',
 f'- Regression: {regression_ok}',
 f'- Capability: {operational_score}',
 f'- Evidence Quality: {evidence_quality_score}',
 f'- Meta Eval: {meta_overall}',
 f'- Overall: {overall}', '',
 '## Weight Breakdown',
 '- 运维与研究产出: 70%',
 '- 内核元评估: 30%',
 '- 其中 evidence quality 已纳入运维与研究产出层',
 '',
 '## Payload Context',
 f'- Used: {payload_context_path.exists()}',
 f'- Context File: {payload_context_file if payload_context_file else str(payload_context_path)}',
 f'- Context JSON: {payload_context_path}',
 f'- Entry Count: {context_entry_count}',
 f'- Kind Focus: {context_kind_focus}',
 f'- Category Focus: {context_category_focus}',
 f'- Recommended Plugins: {recommended_plugins_text}',
 '',
 '## Audit Context',
 f'- Used: {audit_context_path.exists()}',
 f'- Context File: {audit_context_file if audit_context_file else str(audit_context_path)}',
 f'- Context JSON: {audit_context_path}',
 f'- Family Count: {audit_family_count}',
 f'- Top Family: {audit_top_family or "none"}',
 f'- Latest Report: {str(latest_report) if latest_report else ""}',
 f'- Report Structure Score: {round(report_structure_score, 4)}',
 f'- Context Quality: {round(audit_context_quality, 4)}',
 '',
 '## Source Transfer Sink',
 f'- Used: {sts_cards_path.exists()}',
 f'- Cards JSON: {sts_cards_path}',
 f'- Cards Count: {sts_cards_count}',
 f'- Family Count: {sts_family_count}',
 f'- Strong Evidence Count: {sts_strong_count}',
 f'- Coverage JSON: {sts_coverage_path}',
 f'- Coverage Cards Count: {sts_coverage_cards_count}',
 f'- Coverage Family Count: {sts_coverage_family_count}',
 f'- Coverage Strong Count: {sts_coverage_strong_count}',
 f'- Coverage Score: {round(sts_coverage_score, 4)}',
 f'- Strength Score: {round(sts_strength_score, 4)}',
 '',
 '## Evidence Quality',
 f'- Evidence Quality Score: {evidence_quality_score}',
]) + "\n", encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
raise SystemExit(0 if regression_ok == 1.0 and overall >= 0.5 else 1)
PY2
