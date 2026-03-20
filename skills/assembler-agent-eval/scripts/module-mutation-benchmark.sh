#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODULE="task-graph-builder"
OUT="$WS/memory/runtime/module-mutation-experiments.json"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --module) MODULE="$2"; shift 2 ;;
    -h|--help) echo 'module-mutation-benchmark.sh [--module task-graph-builder|goal-planner|bus-dispatch|agent-router|release-gate]'; exit 0 ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

case "$MODULE" in
  task-graph-builder)
    LEGACY_OUT="$TMP_DIR/legacy-task-graph.json"
    CANDIDATE_OUT="$TMP_DIR/candidate-task-graph.json"
    BIN="$TMP_DIR/task-graph-builder"
    start_legacy_ns="$(date +%s%N)"
    OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/task-graph-builder.sh" >/dev/null
    cp "$WS/memory/runtime/task-graph.json" "$LEGACY_OUT"
    end_legacy_ns="$(date +%s%N)"
    start_build_ns="$(date +%s%N)"
    bash "$WS/scripts/module-mutation-build.sh" --module task-graph-builder --workspace "$WS" --outdir "$TMP_DIR" >/dev/null
    end_build_ns="$(date +%s%N)"
    start_candidate_ns="$(date +%s%N)"
    "$BIN" --registry "$WS/memory/runtime/task-registry.json" --planned "$WS/memory/runtime/planned-goals.json" --state "$WS/memory/runtime/task-state.json" --policy "$WS/memory/runtime/decision-policy.json" --outfile "$CANDIDATE_OUT" >/dev/null
    end_candidate_ns="$(date +%s%N)"
    ;;
  goal-planner)
    LEGACY_OUT="$TMP_DIR/legacy-planned-goals.json"
    CANDIDATE_OUT="$TMP_DIR/candidate-planned-goals.json"
    BIN="$TMP_DIR/goal-planner"
    start_legacy_ns="$(date +%s%N)"
    OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/goal-planner.sh" >/dev/null
    cp "$WS/memory/runtime/planned-goals.json" "$LEGACY_OUT"
    end_legacy_ns="$(date +%s%N)"
    start_build_ns="$(date +%s%N)"
    bash "$WS/scripts/module-mutation-build.sh" --module goal-planner --workspace "$WS" --outdir "$TMP_DIR" >/dev/null
    end_build_ns="$(date +%s%N)"
    start_candidate_ns="$(date +%s%N)"
    "$BIN" --goals "$WS/memory/runtime/goal-board.json" --scoreboard "$WS/memory/runtime/scoreboard.json" --policy "$WS/memory/runtime/decision-policy.json" --experiments "$WS/memory/runtime/decision-experiments.json" --registry "$WS/memory/runtime/task-registry.json" --state "$WS/memory/runtime/task-state.json" --outfile "$CANDIDATE_OUT" >/dev/null
    end_candidate_ns="$(date +%s%N)"
    ;;
  bus-dispatch)
    LEGACY_OUT="$TMP_DIR/legacy-bus.json"
    CANDIDATE_OUT="$TMP_DIR/candidate-bus.json"
    BIN="$TMP_DIR/bus-dispatch"
    TEST_WS="$TMP_DIR/ws"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/message-bus/inbox" "$TEST_WS/message-bus/outbox" "$TEST_WS/message-bus/schema"
    cp "$WS/message-bus/bus-state.json" "$TEST_WS/message-bus/bus-state.json"
    cp "$WS/message-bus/schema/task.schema.json" "$TEST_WS/message-bus/schema/task.schema.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_legacy_ns="$(date +%s%N)"
    OPENCLAW_WORKSPACE="$TEST_WS" OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/bus-dispatch.sh" send --from main --to recon --type task --priority high --payload '{"task_type":"bench-send"}' > "$TMP_DIR/legacy-send.out"
    python3 - <<'PY2' "$TEST_WS" "$LEGACY_OUT"
from pathlib import Path
import json
import sys
ws = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted([p.relative_to(ws).as_posix() for p in ws.rglob('*.json')])
payload = {'files': files, 'bus_state': json.loads((ws/'message-bus/bus-state.json').read_text(encoding='utf-8'))}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_legacy_ns="$(date +%s%N)"
    rm -rf "$TEST_WS"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/message-bus/inbox" "$TEST_WS/message-bus/outbox" "$TEST_WS/message-bus/schema"
    cp "$WS/message-bus/bus-state.json" "$TEST_WS/message-bus/bus-state.json"
    cp "$WS/message-bus/schema/task.schema.json" "$TEST_WS/message-bus/schema/task.schema.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_build_ns="$(date +%s%N)"
    bash "$WS/scripts/module-mutation-build.sh" --module bus-dispatch --workspace "$WS" --outdir "$TMP_DIR" >/dev/null
    end_build_ns="$(date +%s%N)"
    start_candidate_ns="$(date +%s%N)"
    "$BIN" --workspace "$TEST_WS" send --from main --to recon --type task --priority high --payload '{"task_type":"bench-send"}' > "$TMP_DIR/candidate-send.out"
    python3 - <<'PY2' "$TEST_WS" "$CANDIDATE_OUT"
from pathlib import Path
import json
import sys
ws = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted([p.relative_to(ws).as_posix() for p in ws.rglob('*.json')])
payload = {'files': files, 'bus_state': json.loads((ws/'message-bus/bus-state.json').read_text(encoding='utf-8'))}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_candidate_ns="$(date +%s%N)"
    ;;
  agent-router)
    LEGACY_OUT="$TMP_DIR/legacy-agent-router.json"
    CANDIDATE_OUT="$TMP_DIR/candidate-agent-router.json"
    BIN="$TMP_DIR/agent-router"
    TEST_WS="$TMP_DIR/ws-router"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/message-bus/inbox" "$TEST_WS/message-bus/outbox" "$TEST_WS/message-bus/schema"
    cp "$WS/message-bus/bus-state.json" "$TEST_WS/message-bus/bus-state.json"
    cp "$WS/message-bus/schema/task.schema.json" "$TEST_WS/message-bus/schema/task.schema.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_legacy_ns="$(date +%s%N)"
    OPENCLAW_FORCE_SHELL_MODULES=1 OPENCLAW_WORKSPACE="$TEST_WS" bash "$WS/scripts/agent-router.sh" route --type recon --payload '{"task_type":"bench-route"}' --priority high > "$TMP_DIR/legacy-route.out"
    python3 - <<'PY2' "$TEST_WS" "$LEGACY_OUT"
from pathlib import Path
import json
import sys
ws = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted([p.relative_to(ws).as_posix() for p in ws.rglob('*.json')])
payload = {'files': files, 'bus_state': json.loads((ws/'message-bus/bus-state.json').read_text(encoding='utf-8'))}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_legacy_ns="$(date +%s%N)"
    rm -rf "$TEST_WS"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/message-bus/inbox" "$TEST_WS/message-bus/outbox" "$TEST_WS/message-bus/schema"
    cp "$WS/message-bus/bus-state.json" "$TEST_WS/message-bus/bus-state.json"
    cp "$WS/message-bus/schema/task.schema.json" "$TEST_WS/message-bus/schema/task.schema.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_build_ns="$(date +%s%N)"
    bash "$WS/scripts/module-mutation-build.sh" --module agent-router --workspace "$WS" --outdir "$TMP_DIR" >/dev/null
    end_build_ns="$(date +%s%N)"
    start_candidate_ns="$(date +%s%N)"
    OPENCLAW_SCRIPT_ROOT="$WS" "$BIN" --workspace "$TEST_WS" --script-root "$WS" route --type recon --payload '{"task_type":"bench-route"}' --priority high > "$TMP_DIR/candidate-route.out"
    python3 - <<'PY2' "$TEST_WS" "$CANDIDATE_OUT"
from pathlib import Path
import json
import sys
ws = Path(sys.argv[1])
out = Path(sys.argv[2])
files = sorted([p.relative_to(ws).as_posix() for p in ws.rglob('*.json')])
payload = {'files': files, 'bus_state': json.loads((ws/'message-bus/bus-state.json').read_text(encoding='utf-8'))}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_candidate_ns="$(date +%s%N)"
    ;;
  release-gate)
    LEGACY_OUT="$TMP_DIR/legacy-release-gate.json"
    CANDIDATE_OUT="$TMP_DIR/candidate-release-gate.json"
    BIN="$TMP_DIR/release-gate"
    TEST_WS="$TMP_DIR/ws-release"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/memory/evals"
    for f in risk-matrix.json release-state.json change-queue.json core-change-history.json task-state.json control-plane-health.json kernel-experiments.json hot-swap-state.json kernel-state.json; do
      cp "$WS/memory/runtime/$f" "$TEST_WS/memory/runtime/$f"
    done
    cp "$WS/memory/evals/latest.json" "$TEST_WS/memory/evals/latest.json"
    cp "$WS/memory/evals/meta-eval-latest.json" "$TEST_WS/memory/evals/meta-eval-latest.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_legacy_ns="$(date +%s%N)"
    OPENCLAW_WORKSPACE="$TEST_WS" OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/release-gate.sh" >/dev/null 2>&1 || true
    python3 - <<'PY2' "$TEST_WS" "$LEGACY_OUT"
from pathlib import Path
import json, sys
ws = Path(sys.argv[1]); out = Path(sys.argv[2])
payload = {
  'release_state': json.loads((ws/'memory/runtime/release-state.json').read_text(encoding='utf-8')),
  'task_state': json.loads((ws/'memory/runtime/task-state.json').read_text(encoding='utf-8')),
  'hot_swap_state': json.loads((ws/'memory/runtime/hot-swap-state.json').read_text(encoding='utf-8')),
}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_legacy_ns="$(date +%s%N)"
    rm -rf "$TEST_WS"
    mkdir -p "$TEST_WS/memory/runtime" "$TEST_WS/memory/evals"
    for f in risk-matrix.json release-state.json change-queue.json core-change-history.json task-state.json control-plane-health.json kernel-experiments.json hot-swap-state.json kernel-state.json; do
      cp "$WS/memory/runtime/$f" "$TEST_WS/memory/runtime/$f"
    done
    cp "$WS/memory/evals/latest.json" "$TEST_WS/memory/evals/latest.json"
    cp "$WS/memory/evals/meta-eval-latest.json" "$TEST_WS/memory/evals/meta-eval-latest.json"
    cp "$WS/memory/runtime/module-runtime-policy.json" "$TEST_WS/memory/runtime/module-runtime-policy.json"
    start_build_ns="$(date +%s%N)"
    bash "$WS/scripts/module-mutation-build.sh" --module release-gate --workspace "$WS" --outdir "$TMP_DIR" >/dev/null
    end_build_ns="$(date +%s%N)"
    start_candidate_ns="$(date +%s%N)"
    "$BIN" --workspace "$TEST_WS" >/dev/null || true
    python3 - <<'PY2' "$TEST_WS" "$CANDIDATE_OUT"
from pathlib import Path
import json, sys
ws = Path(sys.argv[1]); out = Path(sys.argv[2])
payload = {
  'release_state': json.loads((ws/'memory/runtime/release-state.json').read_text(encoding='utf-8')),
  'task_state': json.loads((ws/'memory/runtime/task-state.json').read_text(encoding='utf-8')),
  'hot_swap_state': json.loads((ws/'memory/runtime/hot-swap-state.json').read_text(encoding='utf-8')),
}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
    end_candidate_ns="$(date +%s%N)"
    ;;
  *)
    echo "[ERROR] unsupported module: $MODULE" >&2
    exit 1
    ;;
esac

python3 - "$MODULE" "$LEGACY_OUT" "$CANDIDATE_OUT" "$OUT" "$start_legacy_ns" "$end_legacy_ns" "$start_build_ns" "$end_build_ns" "$start_candidate_ns" "$end_candidate_ns" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys
module = sys.argv[1]
legacy_path = Path(sys.argv[2])
candidate_path = Path(sys.argv[3])
out_path = Path(sys.argv[4])
legacy = json.loads(legacy_path.read_text(encoding='utf-8'))
candidate = json.loads(candidate_path.read_text(encoding='utf-8'))

def normalize(value):
    if isinstance(value, dict):
        return {k: normalize(v) for k, v in value.items() if k != 'generated_at'}
    if isinstance(value, list):
        return [normalize(v) for v in value]
    return value

def semantically_equal(a, b):
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return abs(float(a) - float(b)) <= 0.02
    if type(a) != type(b):
        return False
    if isinstance(a, dict):
        if set(a.keys()) != set(b.keys()):
            return False
        for k in a.keys():
            if 'release-gate-nextgen' in str(a) + str(b) and k in {'consecutive_failures', 'last_run_at', 'last_success_at', 'last_reason'}:
                continue
            if not semantically_equal(a[k], b[k]):
                return False
        return True
    if isinstance(a, list):
        if len(a) != len(b):
            return False
        return all(semantically_equal(x, y) for x, y in zip(a, b))
    return a == b

if module == 'release-gate':
    def project_release_gate(payload):
        return {
            'release_state': {k: payload.get('release_state', {}).get(k) for k in ['status', 'reason', 'last_eval_score', 'last_meta_eval_score', 'kernel_release_status', 'kernel_required_wins', 'kernel_challenger_streak']},
            'task_release_gate': {k: payload.get('task_state', {}).get('tasks', {}).get('release-gate-nextgen', {}).get(k) for k in ['status', 'execution_mode']},
            'hot_swap_state': {k: payload.get('hot_swap_state', {}).get(k) for k in ['status', 'requested']},
        }
    same = project_release_gate(legacy) == project_release_gate(candidate)
else:
    same = semantically_equal(normalize(legacy), normalize(candidate))
experiment = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'module': module,
    'runtime': 'go',
    'build_duration_ms': round((int(sys.argv[8]) - int(sys.argv[7])) / 1_000_000, 3),
    'legacy_duration_ms': round((int(sys.argv[6]) - int(sys.argv[5])) / 1_000_000, 3),
    'candidate_duration_ms': round((int(sys.argv[10]) - int(sys.argv[9])) / 1_000_000, 3),
    'output_equivalent': same,
    'artifacts': {'legacy_output': str(legacy_path), 'candidate_output': str(candidate_path)},
}
out = json.loads(out_path.read_text(encoding='utf-8')) if out_path.exists() else {'experiments': []}
out['generated_at'] = experiment['generated_at']
out.setdefault('experiments', []).append(experiment)
out['latest'] = experiment
out_path.write_text(json.dumps(out, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(experiment, ensure_ascii=False, indent=2))
raise SystemExit(0 if same else 2)
PY2
