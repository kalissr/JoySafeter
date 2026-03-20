#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

MODULE_POLICY="$WS/memory/runtime/module-runtime-policy.json"
GO_BIN="$WS/tools/go/bin/goal-planner"
if [[ "${OPENCLAW_FORCE_SHELL_MODULES:-0}" != "1" && -f "$MODULE_POLICY" && -x "$GO_BIN" ]]; then
  preferred_runtime="$(python3 - "$MODULE_POLICY" <<'PY2'
from pathlib import Path
import json
import sys
policy = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'modules': {}}
print(policy.get('modules', {}).get('goal-planner', {}).get('preferred_runtime', 'shell'))
PY2
)"
  if [[ "$preferred_runtime" == "go" ]]; then
    python3 - "$WS/memory/runtime/module-runtime-events.jsonl" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys
path = Path(sys.argv[1])
entry = {'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'), 'module': 'goal-planner', 'runtime': 'go'}
path.parent.mkdir(parents=True, exist_ok=True)
with path.open('a', encoding='utf-8') as fh:
    fh.write(json.dumps(entry, ensure_ascii=False) + '\n')
PY2
    exec "$GO_BIN" --goals "$WS/memory/runtime/goal-board.json" --scoreboard "$WS/memory/runtime/scoreboard.json" --policy "$WS/memory/runtime/decision-policy.json" --experiments "$WS/memory/runtime/decision-experiments.json" --registry "$WS/memory/runtime/task-registry.json" --state "$WS/memory/runtime/task-state.json" --outfile "$WS/memory/runtime/planned-goals.json"

  fi
fi

GOALS="$WS/memory/runtime/goal-board.json"
SCOREBOARD="$WS/memory/runtime/scoreboard.json"
POLICY="$WS/memory/runtime/decision-policy.json"
EXPERIMENTS="$WS/memory/runtime/decision-experiments.json"
REGISTRY="$WS/memory/runtime/task-registry.json"
STATE="$WS/memory/runtime/task-state.json"
OUTFILE="$WS/memory/runtime/planned-goals.json"

python3 - "$GOALS" "$SCOREBOARD" "$POLICY" "$EXPERIMENTS" "$REGISTRY" "$STATE" "$OUTFILE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

goals = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')).get('goals', [])
scoreboard = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'latest': {}}
policy = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {}
experiments = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {}
registry = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'tasks': []}
state = json.loads(Path(sys.argv[6]).read_text(encoding='utf-8')) if Path(sys.argv[6]).exists() else {'tasks': {}}
latest = scoreboard.get('latest', {})
overall = float(latest.get('overall_score', 0.5))
active_variant = experiments.get('active_variant', policy.get('active_variant', 'baseline'))
variant_policy = experiments.get('variants', {}).get(active_variant, {}).get('policy', {})
weights = variant_policy.get('scoring_weights', policy.get('scoring_weights', {}))
goal_adjustments = variant_policy.get('goal_adjustments', policy.get('goal_adjustments', {}))

w_impact = float(weights.get('impact', 0.35))
w_confidence = float(weights.get('confidence', 0.20))
w_reversibility = float(weights.get('reversibility', 0.10))
w_urgency = float(weights.get('urgency_from_overall', 0.10))
w_expected = float(weights.get('expected_value', 0.15))
w_failure = float(weights.get('failure_penalty', 0.05))
w_research = float(weights.get('research_bonus', 0.05))

now = dt.datetime.now(dt.timezone.utc)
planned = []
for item in goals:
    if item.get('status') != 'active':
        continue
    goal_id = item['id']
    related_tasks = [task for task in registry.get('tasks', []) if goal_id in task.get('goal_ids', [])]
    expected_value = 0.0
    failures = 0
    recent_successes = 0
    research_bonus = 0.0
    for task in related_tasks:
        expected_value += float(task.get('expected_value', 0.5))
        task_state = state.get('tasks', {}).get(task['id'], {})
        failures += int(task_state.get('consecutive_failures', 0))
        last_success_at = task_state.get('last_success_at')
        if last_success_at:
            try:
                success_dt = dt.datetime.strptime(last_success_at, '%Y-%m-%d %H:%M:%S UTC').replace(tzinfo=dt.timezone.utc)
                if (now - success_dt).total_seconds() <= 86400:
                    recent_successes += 1
            except ValueError:
                pass
        if 'research' in task.get('goal_ids', []) or task.get('change_type') == 'task':
            research_bonus += 0.02
    expected_value = round(expected_value / max(len(related_tasks), 1), 4)

    impact = float(item.get('impact', 0))
    confidence = float(item.get('confidence', 0))
    reversibility = float(item.get('reversibility', 0))
    base_score = (
        impact * w_impact +
        confidence * w_confidence +
        reversibility * w_reversibility +
        ((1 - overall) * 10.0) * w_urgency +
        (expected_value * 10.0) * w_expected +
        (recent_successes * 0.5) * w_research
    )
    penalty = float(item.get('cost', 1)) * 0.4 + float(item.get('risk', 1)) * 0.6 + failures * w_failure
    adjustment = float(goal_adjustments.get(goal_id, 0.0))
    score = round(base_score - penalty + adjustment + research_bonus, 3)
    planned.append({
        'id': goal_id,
        'title': item.get('title', goal_id),
        'goal_tags': item.get('goal_tags', []),
        'score': score,
        'status': item.get('status', 'active'),
        'summary': item.get('summary', ''),
        'score_components': {
            'base_score': round(base_score, 3),
            'penalty': round(penalty, 3),
            'adjustment': adjustment,
            'expected_value': expected_value,
            'recent_successes': recent_successes,
            'failure_pressure': failures,
        },
    })

planned.sort(key=lambda row: (-row['score'], row['id']))
payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'overall_score_input': overall,
    'policy_version': policy.get('generated_at', ''),
    'items': planned,
}
payload['active_variant'] = experiments.get('active_variant', policy.get('active_variant', 'baseline'))
payload['experiment_cycle'] = experiments.get('cycle', policy.get('experiment_cycle', 1))
Path(sys.argv[7]).write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
PY2
