#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

QUEUE="$WS/memory/runtime/change-queue.json"
GOAL_ID=""
TITLE=""
CHANGE_TYPE="script"
RISK_LEVEL="medium"
COMMAND=""
TARGET_PATHS=""
VERIFICATION_PLAN="syntax,functional,regression,capability"
ROLLBACK_PLAN="restore sandbox snapshot"
NOTES=""
KERNEL_CHANGE_TYPE=""
RISK_BUDGET="standard"
REQUIRES_META_EVAL="false"
PAYLOAD_CONTEXT_JSON="${OPENCLAW_PAYLOAD_CONTEXT_JSON:-$WS/memory/runtime/payload-task-context-latest.json}"
PAYLOAD_CONTEXT_FILE="${OPENCLAW_PAYLOAD_CONTEXT_FILE:-$WS/memory/runtime/payload-task-context-latest.md}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --goal-id) GOAL_ID="$2"; shift 2 ;;
    --title) TITLE="$2"; shift 2 ;;
    --change-type) CHANGE_TYPE="$2"; shift 2 ;;
    --risk-level) RISK_LEVEL="$2"; shift 2 ;;
    --command) COMMAND="$2"; shift 2 ;;
    --target-paths) TARGET_PATHS="$2"; shift 2 ;;
    --verification-plan) VERIFICATION_PLAN="$2"; shift 2 ;;
    --rollback-plan) ROLLBACK_PLAN="$2"; shift 2 ;;
    --notes) NOTES="$2"; shift 2 ;;
    --kernel-change-type) KERNEL_CHANGE_TYPE="$2"; shift 2 ;;
    --risk-budget) RISK_BUDGET="$2"; shift 2 ;;
    --requires-meta-eval) REQUIRES_META_EVAL="$2"; shift 2 ;;
    -h|--help) echo "Usage: $0 --goal-id <id> --title <title> --command <cmd> --target-paths path1,path2"; exit 0 ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

[[ -n "$GOAL_ID" && -n "$TITLE" && -n "$COMMAND" ]] || { echo "[ERROR] goal, title and command are required" >&2; exit 1; }
IFS=',' read -r -a target_list <<< "$TARGET_PATHS"
for path in "${target_list[@]}"; do
  [[ -z "$path" ]] && continue
  bash "$WS/scripts/policy-check.sh" --path "$path" >/dev/null
done
bash "$WS/scripts/policy-check.sh" --command "$COMMAND" >/dev/null
CHANGE_ID="$(slugify "${GOAL_ID}-${TITLE}-$(date -u +%Y%m%d%H%M%S)")"

python3 - "$QUEUE" "$CHANGE_ID" "$GOAL_ID" "$TITLE" "$CHANGE_TYPE" "$RISK_LEVEL" "$COMMAND" "$TARGET_PATHS" "$VERIFICATION_PLAN" "$ROLLBACK_PLAN" "$NOTES" "$KERNEL_CHANGE_TYPE" "$RISK_BUDGET" "$REQUIRES_META_EVAL" "$PAYLOAD_CONTEXT_JSON" "$PAYLOAD_CONTEXT_FILE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys
queue_path = Path(sys.argv[1])
data = json.loads(queue_path.read_text(encoding='utf-8')) if queue_path.exists() else {'generated_at': '', 'items': []}
payload_context_json = Path(sys.argv[15])
payload_context_file = sys.argv[16]
payload_context = json.loads(payload_context_json.read_text(encoding='utf-8')) if payload_context_json.exists() else {'results': [], 'category_distribution': {}, 'selection': {}}
item = {
  'id': sys.argv[2],
  'goal_id': sys.argv[3],
  'title': sys.argv[4],
  'change_type': sys.argv[5],
  'risk_level': sys.argv[6],
  'command': sys.argv[7],
  'target_paths': [part for part in sys.argv[8].split(',') if part],
  'verification_plan': [part for part in sys.argv[9].split(',') if part],
  'rollback_plan': sys.argv[10],
  'notes': sys.argv[11],
  'kernel_change_type': sys.argv[12],
  'risk_budget': sys.argv[13],
  'requires_meta_eval': sys.argv[14].lower() == 'true',
  'status': 'queued',
  'created_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
  'sandbox_dir': '',
  'payload_context': {
    'used': payload_context_json.exists(),
    'file': payload_context_file if payload_context_file else str(payload_context_json),
    'json_file': str(payload_context_json),
    'entry_count': len(payload_context.get('results', [])),
    'category_focus': payload_context.get('category_distribution', {}),
    'selection_query': payload_context.get('selection', {}).get('query', ''),
  },
  'result': {},
}
data['generated_at'] = item['created_at']
data.setdefault('items', []).append(item)
queue_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(item, ensure_ascii=False, indent=2))
PY2
