#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

REGISTRY="$WS/memory/runtime/task-registry.json"
STATE="$WS/memory/runtime/task-state.json"
SCOREBOARD="$WS/memory/runtime/scoreboard.json"
POLICY="$WS/memory/runtime/decision-policy.json"
QUEUE="$WS/memory/runtime/change-queue.json"
KERNEL_QUEUE="$WS/memory/runtime/kernel-change-queue.json"
KERNEL_SCAN="$WS/memory/runtime/kernel-scan-latest.json"
KERNEL_EXPERIMENTS="$WS/memory/runtime/kernel-experiments.json"
MODULE_EXPERIMENTS="$WS/memory/runtime/module-mutation-experiments.json"
CODE_ANALYSIS="$WS/memory/runtime/code-analysis-latest.json"
OUTFILE="$WS/memory/runtime/kernel-proposals.json"
PAYLOAD_CONTEXT_JSON="${OPENCLAW_PAYLOAD_CONTEXT_JSON:-$WS/memory/runtime/payload-task-context-latest.json}"
PAYLOAD_CONTEXT_FILE="${OPENCLAW_PAYLOAD_CONTEXT_FILE:-$WS/memory/runtime/payload-task-context-latest.md}"
PLUGIN_HISTORY="$WS/memory/runtime/plugin-recommendation-history.jsonl"

python3 - "$REGISTRY" "$STATE" "$SCOREBOARD" "$POLICY" "$QUEUE" "$KERNEL_QUEUE" "$KERNEL_SCAN" "$KERNEL_EXPERIMENTS" "$MODULE_EXPERIMENTS" "$CODE_ANALYSIS" "$OUTFILE" "$PAYLOAD_CONTEXT_JSON" "$PAYLOAD_CONTEXT_FILE" "$PLUGIN_HISTORY" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import re
import sys

registry = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'tasks': []}
state = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'tasks': {}}
scoreboard = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'latest': {}}
policy = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {}
queue = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'items': []}
kernel_queue = json.loads(Path(sys.argv[6]).read_text(encoding='utf-8')) if Path(sys.argv[6]).exists() else {'items': []}
kernel_scan = json.loads(Path(sys.argv[7]).read_text(encoding='utf-8')) if Path(sys.argv[7]).exists() else {'metrics': {}, 'health': {}}
kernel_experiments = json.loads(Path(sys.argv[8]).read_text(encoding='utf-8')) if Path(sys.argv[8]).exists() else {'latest_window': {}, 'windows': []}
module_experiments = json.loads(Path(sys.argv[9]).read_text(encoding='utf-8')) if Path(sys.argv[9]).exists() else {'latest': {}, 'experiments': []}
code_analysis = json.loads(Path(sys.argv[10]).read_text(encoding='utf-8')) if Path(sys.argv[10]).exists() else {'findings': []}
outfile = Path(sys.argv[11])
payload_context_path = Path(sys.argv[12])
payload_context_file = sys.argv[13]
plugin_history_path = Path(sys.argv[14])
payload_context = json.loads(payload_context_path.read_text(encoding='utf-8')) if payload_context_path.exists() else {'results': [], 'category_distribution': {}, 'selection': {}}

latest = scoreboard.get('latest', {})
overall = float(latest.get('overall_score', 0.5))
task_policy = policy.get('task_policy', {})
deprioritize_after = int(task_policy.get('deprioritize_after_failures', 2))
quarantine_after = int(task_policy.get('quarantine_after_failures', 4))
latest_window = kernel_experiments.get('latest_window', {})
comparison = latest_window.get('comparison', {})
latest_module = module_experiments.get('latest', {})

queued_titles = set()
for source in (queue.get('items', []), kernel_queue.get('items', [])):
    for item in source:
        if item.get('status') in {'queued', 'executed', 'promoted', 'candidate', 'benchmarked', 'rejected'}:
            queued_titles.add(item.get('title'))

proposals = []

def make_id(prefix, slug):
    return f'{prefix}-{slug}-{dt.datetime.now(dt.timezone.utc).strftime("%H%M%S")}'

def slugify(value):
    value = value.lower().strip()
    value = re.sub(r'[^a-z0-9._-]+', '-', value)
    value = re.sub(r'-+', '-', value).strip('-')
    return value or 'item'

def add_proposal(row):
    if row['title'] not in queued_titles:
        proposals.append(row)
        queued_titles.add(row['title'])


plugin_goal_map = {
    'auth-bypass-saml-oauth-plugin': {
        'strengthen-verification': 0.10,
        'governed-release': 0.05,
    },
    'payload-knowledgebase-productization': {
        'learning-to-engineering': 0.12,
    },
    'case-backed-security-plugin': {
        'governed-release': 0.08,
        'learning-to-engineering': 0.05,
    },
}

plugin_history_rows = []
if plugin_history_path.exists():
    for raw in plugin_history_path.read_text(encoding='utf-8', errors='ignore').splitlines()[-200:]:
        raw = raw.strip()
        if not raw:
            continue
        try:
            plugin_history_rows.append(json.loads(raw))
        except Exception:
            continue

plugin_stats = {}
for row in plugin_history_rows:
    task_id = row.get('task_id', '')
    for rec in row.get('recommended_plugins', []) or []:
        plugin_name = rec.get('plugin_name', '')
        if not plugin_name:
            continue
        stat = plugin_stats.setdefault(plugin_name, {
            'count': 0,
            'tasks': set(),
            'source_dir': rec.get('source_dir', ''),
            'plugin_manifest': rec.get('plugin_manifest', ''),
            'marketplace': rec.get('marketplace', ''),
            'install_hint': rec.get('install_hint', ''),
            'latest_generated_at': row.get('generated_at', ''),
        })
        stat['count'] += 1
        if task_id:
            stat['tasks'].add(task_id)
        stat['latest_generated_at'] = row.get('generated_at', stat['latest_generated_at'])

for plugin_name, stat in plugin_stats.items():
    task_count = len(stat['tasks'])
    if stat['count'] < 3 and task_count < 2:
        continue
    adjustments = plugin_goal_map.get(plugin_name, {'learning-to-engineering': 0.06})
    add_proposal({
        'id': make_id('plugin', slugify(plugin_name)),
        'type': 'goal_adjustment',
        'title': f'Prioritize plugin activation for {plugin_name}',
        'confidence': 0.73,
        'risk_level': 'low',
        'kernel_change_type': 'knowledge_core',
        'target_paths': ['memory/runtime/decision-policy.json', '.claude-plugin/marketplace.json', stat.get('source_dir', '')],
        'reason': f'{plugin_name} was recommended {stat["count"]} times across {task_count} tasks; prioritize activation and maintenance so repeated task patterns get a more stable plugin-backed workflow.',
        'patch': {
            'plugin_name': plugin_name,
            'source_dir': stat.get('source_dir', ''),
            'plugin_manifest': stat.get('plugin_manifest', ''),
            'marketplace': stat.get('marketplace', ''),
            'recommendation_count': stat['count'],
            'distinct_tasks': task_count,
            'goal_adjustments': {k: round(float(policy.get('goal_adjustments', {}).get(k, 0.0)) + v, 3) for k, v in adjustments.items()},
        },
        'status': 'pending',
    })

module_sources = {
    'task-graph-builder': 'tools/go/taskgraph_builder/main.go',
    'goal-planner': 'tools/go/goal_planner/main.go',
    'bus-dispatch': 'tools/go/bus_dispatch/main.go',
    'agent-router': 'tools/go/agent_router/main.go',
    'release-gate': 'tools/go/release_gate/main.go',
}

context_results = payload_context.get('results', [])
context_category_distribution = payload_context.get('category_distribution', {}) or {}
context_kind_counts = {}
for item in context_results:
    kind = item.get('kind', 'unknown')
    context_kind_counts[kind] = context_kind_counts.get(kind, 0) + 1
context_title = (payload_context.get('task') or {}).get('name') or (payload_context.get('task') or {}).get('id') or 'latest-task'
if context_results and context_kind_counts.get('skill', 0) == 0 and context_kind_counts.get('script', 0) == 0:
    add_proposal({
        'id': make_id('context', slugify(context_title)),
        'type': 'goal_adjustment',
        'title': f'Boost structured context for {context_title}',
        'confidence': 0.71,
        'risk_level': 'low',
        'kernel_change_type': 'knowledge_core',
        'target_paths': ['memory/runtime/decision-policy.json', 'tools/payload-knowledgebase/catalog.v1.json'],
        'reason': f'Current payload context for {context_title} is dominated by learning entries; boost learning-to-engineering to convert context into executable skills and scripts.',
        'patch': {
            'goal_adjustments': {
                'learning-to-engineering': round(float(policy.get('goal_adjustments', {}).get('learning-to-engineering', 0.0)) + 0.12, 3),
                'strengthen-verification': round(float(policy.get('goal_adjustments', {}).get('strengthen-verification', 0.0)) + 0.05, 3),
            }
        },
        'status': 'pending',
    })

if context_category_distribution.get('payload-knowledgebase', 0) > 0:
    export_state = state.get('tasks', {}).get('export-payload-knowledgebase', {})
    if export_state.get('status') != 'ok':
        add_proposal({
            'id': make_id('context', 'refresh-payload-knowledgebase'),
            'type': 'task_tuning',
            'title': 'Prioritize payload knowledgebase export',
            'confidence': 0.69,
            'risk_level': 'low',
            'kernel_change_type': 'knowledge_core',
            'target_paths': ['memory/runtime/task-registry.json', 'tools/payload-knowledgebase/catalog.v1.json'],
            'reason': 'Payload knowledgebase is part of the active task context, but the export task is not currently healthy; raise priority so context stays fresh.',
            'patch': {
                'task_id': 'export-payload-knowledgebase',
                'priority_delta': 4,
                'cooldown_minutes': 60,
                'kernel_managed': True,
            },
            'status': 'pending',
        })

for task in registry.get('tasks', []):
    task_id = task['id']
    task_state = state.get('tasks', {}).get(task_id, {})
    failures = int(task_state.get('consecutive_failures', 0))
    title = task.get('name', task_id)
    if failures >= quarantine_after:
        add_proposal({
            'id': make_id('kernel', slugify(task_id)),
            'type': 'task_tuning',
            'title': f'Quarantine {task_id}',
            'confidence': 0.92,
            'risk_level': 'high',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/task-registry.json'],
            'reason': f'{title} has {failures} consecutive failures, quarantine and extend cooldown.',
            'patch': {
                'task_id': task_id,
                'priority_delta': -10,
                'cooldown_minutes': max(int(task.get('cooldown_minutes', 15)), 180),
                'expected_value': round(max(float(task.get('expected_value', 0.5)) * 0.8, 0.1), 3),
                'kernel_managed': True,
            },
            'status': 'pending',
        })
        continue
    if failures >= deprioritize_after:
        add_proposal({
            'id': make_id('kernel', slugify(task_id)),
            'type': 'task_tuning',
            'title': f'Deprioritize {task_id}',
            'confidence': 0.82,
            'risk_level': 'medium',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/task-registry.json'],
            'reason': f'{title} is repeatedly failing, lower priority and lengthen cooldown.',
            'patch': {
                'task_id': task_id,
                'priority_delta': -5,
                'cooldown_minutes': max(int(task.get('cooldown_minutes', 15)), 90),
                'kernel_managed': True,
            },
            'status': 'pending',
        })
    elif task_state.get('status') in {'ok', 'promoted'} and task.get('kernel_managed') and overall < 0.9:
        add_proposal({
            'id': make_id('kernel', slugify(task_id)),
            'type': 'task_tuning',
            'title': f'Promote healthy {task_id}',
            'confidence': 0.68,
            'risk_level': 'medium',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/task-registry.json'],
            'reason': f'{title} is stable after previous tuning, gently restore priority.',
            'patch': {
                'task_id': task_id,
                'priority_delta': 3,
                'cooldown_minutes': max(int(task.get('cooldown_minutes', 15)), 30),
                'kernel_managed': True,
            },
            'status': 'pending',
        })

if overall < 0.75:
    add_proposal({
        'id': make_id('policy', 'raise-verification-weight'),
        'type': 'goal_adjustment',
        'title': 'Raise verification goal weight',
        'confidence': 0.74,
        'risk_level': 'medium',
        'kernel_change_type': 'decision_core',
        'target_paths': ['memory/runtime/decision-policy.json'],
        'reason': 'Overall score fell below target, bias the planner toward verification and governed release.',
        'patch': {
            'goal_adjustments': {
                'strengthen-verification': round(float(policy.get('goal_adjustments', {}).get('strengthen-verification', 0.0)) + 0.5, 3),
                'governed-release': round(float(policy.get('goal_adjustments', {}).get('governed-release', 0.0)) + 0.3, 3),
            }
        },
        'status': 'pending',
    })

if comparison:
    winner = comparison.get('winner', 'baseline')
    quality_delta = float(comparison.get('quality_delta', 0.0))
    resource_regression = float(comparison.get('resource_regression', 0.0))
    forced_fail = bool(comparison.get('forced_fail', False))
    if forced_fail:
        add_proposal({
            'id': make_id('policy', 'tighten-kernel-guardrails'),
            'type': 'json_merge',
            'title': 'Tighten kernel sandbox guardrails',
            'confidence': 0.9,
            'risk_level': 'high',
            'kernel_change_type': 'governance_core',
            'target_paths': ['memory/runtime/decision-policy.json'],
            'reason': 'Latest challenger failed kernel safety gate, tighten cooldown and failure penalties before next mutation.',
            'patch': {
                'task_policy': {
                    'cooldown_penalty_weight': round(min(float(task_policy.get('cooldown_penalty_weight', 0.15)) + 0.05, 0.4), 3),
                    'quarantine_after_failures': max(2, quarantine_after - 1),
                },
                'goal_adjustments': {
                    'governed-release': round(float(policy.get('goal_adjustments', {}).get('governed-release', 0.0)) + 0.1, 3),
                },
            },
            'status': 'pending',
        })
    elif winner == 'baseline' and abs(quality_delta) <= 0.01 and resource_regression <= 0.02:
        add_proposal({
            'id': make_id('policy', 'expand-kernel-exploration'),
            'type': 'json_merge',
            'title': 'Expand kernel exploration window',
            'confidence': 0.72,
            'risk_level': 'medium',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/decision-policy.json'],
            'reason': 'Baseline only narrowly won; increase kernel exploration pressure for the next challenger.',
            'patch': {
                'scoring_weights': {
                    'expected_value': round(min(float(policy.get('scoring_weights', {}).get('expected_value', 0.15)) + 0.03, 0.35), 3),
                    'research_bonus': round(min(float(policy.get('scoring_weights', {}).get('research_bonus', 0.05)) + 0.02, 0.15), 3),
                },
                'goal_adjustments': {
                    'strengthen-autonomy-kernel': round(float(policy.get('goal_adjustments', {}).get('strengthen-autonomy-kernel', 0.0)) + 0.12, 3),
                },
            },
            'status': 'pending',
        })
    elif winner == 'challenger' and quality_delta > 0:
        add_proposal({
            'id': make_id('policy', 'stabilize-winning-challenger'),
            'type': 'json_merge',
            'title': 'Stabilize winning challenger policy',
            'confidence': 0.7,
            'risk_level': 'medium',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/decision-policy.json'],
            'reason': 'Challenger improved quality; preserve kernel learning while keeping rollout guardrails.',
            'patch': {
                'goal_adjustments': {
                    'strengthen-autonomy-kernel': round(float(policy.get('goal_adjustments', {}).get('strengthen-autonomy-kernel', 0.0)) + 0.08, 3),
                    'governed-release': round(float(policy.get('goal_adjustments', {}).get('governed-release', 0.0)) + 0.05, 3),
                },
            },
            'status': 'pending',
        })

if float(kernel_scan.get('metrics', {}).get('message_latency_ms', 0.0)) > 500:
    add_proposal({
        'id': make_id('policy', 'reduce-latency-pressure'),
        'type': 'json_merge',
        'title': 'Reduce kernel latency pressure',
        'confidence': 0.76,
        'risk_level': 'medium',
        'kernel_change_type': 'eval_core',
        'target_paths': ['memory/runtime/decision-policy.json'],
        'reason': 'Kernel message latency is elevated; increase cooldown and damp risky oscillation.',
        'patch': {
            'task_policy': {
                'success_boost_window_hours': min(48, int(task_policy.get('success_boost_window_hours', 24)) + 6),
                'cooldown_penalty_weight': round(min(float(task_policy.get('cooldown_penalty_weight', 0.15)) + 0.02, 0.4), 3),
            },
        },
        'status': 'pending',
    })

if latest_module and latest_module.get('output_equivalent'):
    module = latest_module.get('module', '')
    legacy_ms = float(latest_module.get('legacy_duration_ms', 0.0) or 0.0)
    candidate_ms = float(latest_module.get('candidate_duration_ms', 0.0) or 0.0)
    source_path = module_sources.get(module)
    speedup = (legacy_ms / candidate_ms) if candidate_ms > 0 else 0.0
    if source_path and speedup >= 2.0:
        add_proposal({
            'id': make_id('module', slugify(module)),
            'type': 'module_port',
            'title': f'Promote Go runtime for {module}',
            'confidence': 0.88,
            'risk_level': 'medium',
            'kernel_change_type': 'decision_core',
            'target_paths': ['memory/runtime/module-runtime-policy.json', source_path],
            'reason': f'Module mutation benchmark passed with semantic equivalence and speedup={speedup:.2f}x.',
            'patch': {
                'module': module,
                'runtime': 'go',
                'binary_path': f'tools/go/bin/{module}',
                'source_path': source_path,
            },
            'status': 'pending',
        })

# ── Code self-optimisation proposals (code_refactor) ─────────────────────────
for finding in code_analysis.get('findings', []):
    file_path = finding.get('file', '')
    lang = finding.get('lang', '')
    for signal in finding.get('signals', []):
        sig_type = signal.get('type', '')
        snippet  = signal.get('snippet', '')
        line_no  = signal.get('line', 0)
        if not file_path or not snippet:
            continue

        # Only generate if file is readable
        try:
            src_text = (Path(outfile).parent.parent.parent / file_path).read_text(encoding='utf-8')
        except Exception:
            continue

        # Build a concrete patch depending on signal type
        if sig_type == 'shell_exec_in_go' and lang == 'go':
            # agent_router still shells out – flag it, patch will be manual LLM-driven
            add_proposal({
                'id': make_id('refactor', slugify(file_path[:20] + '-drop-shell')),
                'type': 'code_refactor',
                'title': f'Drop shell exec in {file_path}',
                'confidence': 0.78,
                'risk_level': 'medium',
                'kernel_change_type': 'decision_core',
                'target_paths': [file_path],
                'reason': f'Line {line_no}: exec.Command("bash"...) can be replaced with direct Go bus-dispatch call to eliminate fork overhead.',
                'patch': {
                    'target_file': file_path,
                    'original': 'exec.Command("bash", filepath.Join(scriptRoot, "scripts", "bus-dispatch.sh"), "send",',
                    'replacement': 'exec.Command(filepath.Join(scriptRoot, "tools", "go", "bin", "bus-dispatch"), "--workspace", ws, "send",',
                    'note': 'Replace bash invocation with direct Go binary call',
                },
                'status': 'pending',
            })

        elif sig_type in ('sequential_read', 'sequential_write') and lang == 'go' and 'workers/' in file_path:
            # Check if wg parallel pattern already exists in file
            if 'wg.Wait()' in src_text:
                continue
            add_proposal({
                'id': make_id('refactor', slugify(file_path[:20] + '-parallel-io')),
                'type': 'code_refactor',
                'title': f'Parallelise JSON I/O in {file_path}',
                'confidence': 0.85,
                'risk_level': 'low',
                'kernel_change_type': 'decision_core',
                'target_paths': [file_path],
                'reason': f'Multiple sequential readJSON/writeJSON calls detected (line ~{line_no}). Converting to concurrent goroutines reduces latency by 30-50 percent.',
                'patch': {
                    'target_file': file_path,
                    'note': 'Add sync.WaitGroup parallel reads – requires structural refactor, generated via code-refactor-sandbox.sh',
                    'refactor_mode': 'parallel_io',
                },
                'status': 'pending',
            })

        elif sig_type == 'marshal_in_loop' and lang == 'go':
            if 'json.NewEncoder' in src_text:
                continue
            add_proposal({
                'id': make_id('refactor', slugify(file_path[:20] + '-streaming-enc')),
                'type': 'code_refactor',
                'title': f'Use streaming encoder in {file_path}',
                'confidence': 0.82,
                'risk_level': 'low',
                'kernel_change_type': 'decision_core',
                'target_paths': [file_path],
                'reason': f'json.MarshalIndent inside parallel write loop (line {line_no}) – stream encode instead to reduce allocations.',
                'patch': {
                    'target_file': file_path,
                    'original': 'b, _ := json.MarshalIndent(data, "", "  ")',
                    'replacement': 'var buf bytes.Buffer; enc := json.NewEncoder(&buf); enc.SetIndent("", "  "); _ = enc.Encode(data); b := buf.Bytes()',
                    'note': 'Switch from MarshalIndent to streaming NewEncoder in parallel write goroutine',
                },
                'status': 'pending',
            })

proposals.sort(key=lambda row: (-row['confidence'], row['title']))
payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'source_score': overall,
    'latest_kernel_window': latest_window.get('id', ''),
    'latest_module_experiment': latest_module.get('module', ''),
    'payload_context': {
        'used': payload_context_path.exists(),
        'file': payload_context_file if payload_context_file else str(payload_context_path),
        'json_file': str(payload_context_path),
        'entry_count': len(context_results),
        'kind_focus': context_kind_counts,
        'category_focus': context_category_distribution,
        'selection_query': payload_context.get('selection', {}).get('query', ''),
        'task_name': context_title,
    },
    'items': proposals[:12],
}
outfile.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
PY2
