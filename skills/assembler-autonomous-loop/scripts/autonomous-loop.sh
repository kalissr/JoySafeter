#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"
ensure_workspace_runtime "$WS"
LEGACY="$WS/scripts/autonomous-loop.legacy.sh"
HEALTH="$WS/memory/runtime/control-plane-health.json"
TASK_ID=""
NO_LEARNING=0

heartbeat() {
  local phase="$1" status="$2" rc="${3:-0}"
  python3 - "$WS/memory/runtime/kernel-heartbeat.json" "$WS/memory/runtime/kernel-state.json" "$phase" "$status" "$rc" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import os
import sys
heartbeat_path = Path(sys.argv[1])
kernel_state_path = Path(sys.argv[2])
phase = sys.argv[3]
status = sys.argv[4]
rc = int(sys.argv[5])
state = json.loads(kernel_state_path.read_text(encoding='utf-8')) if kernel_state_path.exists() else {}
payload = {'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),'phase': phase,'status': status,'returncode': rc,'pid': os.getpid(),'workspace': state.get('active_workspace', ''),'active_kernel': state.get('active_kernel', 'baseline')}
heartbeat_path.parent.mkdir(parents=True, exist_ok=True)
heartbeat_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
PY2
}

run_debate_pipeline() {
  local maybe_task="${1:-}"
  if [[ -n "$maybe_task" ]]; then
    bash "$WS/scripts/debate-open.sh" --task-id "$maybe_task" >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-collect.sh" --task-id "$maybe_task" >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-rebuttal.sh" --task-id "$maybe_task" >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-judge.sh" --task-id "$maybe_task" >/dev/null 2>&1 || true
  else
    bash "$WS/scripts/debate-open.sh" --auto >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-collect.sh" --auto >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-rebuttal.sh" --auto >/dev/null 2>&1 || true
    bash "$WS/scripts/debate-judge.sh" --auto >/dev/null 2>&1 || true
  fi
}

can_execute_task() {
  python3 - "$WS/memory/runtime/debate-state.json" "$1" <<'PY2'
from pathlib import Path
import json
import sys
state = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'active': {}, 'history': {}}
task_id = sys.argv[2]
record = state.get('active', {}).get(task_id) or state.get('history', {}).get(task_id) or {}
verdict = record.get('verdict', '')
status = record.get('status', '')
if verdict in {'approve', 'fast_approve'}:
    print('ok')
elif status == 'archived' and verdict in {'approve', 'fast_approve'}:
    print('ok')
else:
    print('blocked')
PY2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task) TASK_ID="$2"; shift 2 ;;
    --no-learning) NO_LEARNING=1; shift ;;
    -h|--help) echo 'autonomous-loop.sh [--task <id>] [--no-learning]'; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1"; exit 1 ;;
  esac
done

bash "$WS/scripts/kernel-constitution.sh" >/dev/null 2>&1 || true
heartbeat start running 0

if ! bash "$WS/scripts/control-plane-self-check.sh" --auto-restore >/dev/null 2>&1; then
  python3 - "$WS/memory/runtime/task-state.json" "$WS/memory/runtime/release-state.json" "$HEALTH" <<'PY_PRE'
from pathlib import Path
import datetime as dt
import json
import sys
state_path = Path(sys.argv[1]); release_path = Path(sys.argv[2]); health_path = Path(sys.argv[3])
health = json.loads(health_path.read_text(encoding='utf-8')) if health_path.exists() else {'blockers': ['control plane self-check failed']}
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
reason = '; '.join(health.get('blockers', [])[:3]) or 'control plane self-check failed'
state = json.loads(state_path.read_text(encoding='utf-8')) if state_path.exists() else {'generated_at': '', 'tasks': {}}
state['generated_at'] = now
entry = state.setdefault('tasks', {}).setdefault('control-plane-self-check', {})
entry['status'] = 'failed'; entry['execution_mode'] = 'nextgen'; entry['last_run_at'] = now; entry['last_reason'] = reason; entry['consecutive_failures'] = int(entry.get('consecutive_failures', 0)) + 1
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
release = json.loads(release_path.read_text(encoding='utf-8')) if release_path.exists() else {}
release['generated_at'] = now; release['status'] = 'frozen'; release['reason'] = f'control plane unhealthy: {reason}'
release_path.write_text(json.dumps(release, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY_PRE
  heartbeat self-check failed 1
  exit 1
fi

selected_task="$TASK_ID"
selected_mode="legacy"

if [[ -n "$selected_task" ]]; then
  run_debate_pipeline "$selected_task"
else
  bash "$WS/scripts/goal-planner.sh" >/dev/null 2>&1 || true
  bash "$WS/scripts/task-graph-builder.sh" >/dev/null 2>&1 || true
  run_debate_pipeline
  bash "$WS/scripts/task-graph-builder.sh" >/dev/null 2>&1 || true
  read -r selected_task selected_mode < <(python3 - "$WS/memory/runtime/task-graph.json" "$WS/memory/evals/meta-eval-latest.json" "$WS/memory/runtime/change-queue.json" "$WS/memory/runtime/kernel-proposals.json" <<'PY2'
from pathlib import Path
import json
import sys

graph = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')) if Path(sys.argv[1]).exists() else {'nodes': []}
meta_eval = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'metrics': {'overall_score': 0.0}}
queue = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'items': []}
proposals = json.loads(Path(sys.argv[4]).read_text(encoding='utf-8')) if Path(sys.argv[4]).exists() else {'items': []}
meta_score = float(meta_eval.get('metrics', {}).get('overall_score', 0.0))
has_queued_change = any(item.get('status') == 'queued' for item in queue.get('items', []))
has_pending_proposal = any(item.get('status', 'pending') == 'pending' for item in proposals.get('items', []))
prefer_kernel_cycle = meta_score < 0.75 or has_queued_change or has_pending_proposal
kernel_order = ['validate-system', 'meta-eval', 'decision-ab-experiment', 'kernel-advisor', 'apply-kernel-proposal', 'execute-kernel-change-queue', 'release-gate-nextgen']
eligible = [node for node in graph.get('nodes', []) if node.get('status') == 'eligible']
if prefer_kernel_cycle:
    by_id = {node['id']: node for node in eligible}
    for task_id in kernel_order:
        node = by_id.get(task_id)
        if node:
            print(node['id'], node.get('execution_mode', 'legacy'))
            raise SystemExit(0)
for node in eligible:
    print(node['id'], node.get('execution_mode', 'legacy'))
    raise SystemExit(0)
PY2
)
fi

if [[ -n "$selected_task" ]]; then
  run_debate_pipeline "$selected_task"
  bash "$WS/scripts/task-graph-builder.sh" >/dev/null 2>&1 || true
  if [[ "$(can_execute_task "$selected_task")" != "ok" ]]; then
    heartbeat debate blocked 2
    exit 2
  fi
fi

rc=0
if [[ -n "$selected_task" ]]; then
  if [[ "$selected_mode" == "nextgen" ]]; then
    set +e
    bash "$WS/scripts/repair-task.sh" --task "$selected_task"
    rc=$?
    set -e
  elif [[ -f "$LEGACY" ]]; then
    args=(--task "$selected_task")
    if [[ "$NO_LEARNING" -eq 1 ]]; then args+=(--no-learning); fi
    set +e
    bash "$LEGACY" "${args[@]}"
    rc=$?
    set -e
  fi
elif [[ -f "$LEGACY" ]]; then
  args=()
  if [[ "$NO_LEARNING" -eq 1 ]]; then args+=(--no-learning); fi
  set +e
  bash "$LEGACY" "${args[@]}"
  rc=$?
  set -e
fi

if [[ -n "$selected_task" ]]; then
  final_status="failed"
  [[ "$rc" -eq 0 ]] && final_status="success"
  bash "$WS/scripts/debate-archive.sh" --task-id "$selected_task" --final-status "$final_status" >/dev/null 2>&1 || true
fi

python3 - "$WS/memory/runtime/task-state.json" "$selected_task" "$selected_mode" "$rc" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys
state_path = Path(sys.argv[1]); task_id = sys.argv[2]; mode = sys.argv[3]; rc = int(sys.argv[4])
state = json.loads(state_path.read_text(encoding='utf-8')) if state_path.exists() else {'generated_at': '', 'tasks': {}}
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
state['generated_at'] = now
entry = state.setdefault('tasks', {}).setdefault('control-plane-self-check', {})
entry['status'] = 'ok'; entry['execution_mode'] = 'nextgen'; entry['last_run_at'] = now; entry['last_success_at'] = now; entry['consecutive_failures'] = 0; entry['last_reason'] = 'critical scripts healthy'
if task_id:
    task_entry = state.setdefault('tasks', {}).setdefault(task_id, {})
    task_entry['status'] = 'ok' if rc == 0 else 'failed'
    task_entry['execution_mode'] = mode
    task_entry['last_run_at'] = now
    if rc == 0:
        task_entry['last_success_at'] = now
        task_entry['consecutive_failures'] = 0
    else:
        task_entry['consecutive_failures'] = int(task_entry.get('consecutive_failures', 0)) + 1
state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2

heartbeat finish "$( [[ "$rc" -eq 0 ]] && echo ok || echo failed )" "$rc"
exit "$rc"
