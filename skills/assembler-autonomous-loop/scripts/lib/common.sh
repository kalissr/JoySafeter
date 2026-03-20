#!/usr/bin/env bash
set -euo pipefail

ws_root() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  cd "$script_dir/.." && pwd
}

controller_ws() {
  if [[ -n "${OPENCLAW_CONTROLLER_WORKSPACE:-}" ]]; then
    printf '%s\n' "$OPENCLAW_CONTROLLER_WORKSPACE"
  else
    ws_root
  fi
}

ensure_runtime_layout() {
  local ws="${1:-$(ws_root)}"
  mkdir -p \
    "$ws/scripts" \
    "$ws/scripts/lib" \
    "$ws/memory/runtime" \
    "$ws/memory/evals" \
    "$ws/memory/innovation" \
    "$ws/memory/learning" \
    "$ws/memory/debate/active" \
    "$ws/memory/debate/archive" \
    "$ws/memory/debate/templates" \
    "$ws/skills/generated" \
    "$ws/skills/promoted" \
    "$ws/docs" \
    "$ws/.sandbox" \
    "$ws/memory/runtime/core-snapshots" \
    "$ws/memory/runtime/kernel-lkg-snapshots" \
    "$ws/memory/runtime/payload-contexts" \
    "$ws/memory/runtime/workspace-state"
}

ensure_workspace_runtime() {
  local ws="${1:-$(ws_root)}"
  ensure_runtime_layout "$ws"
  json_ensure "$ws/memory/runtime/workspaces.json" '{"generated_at": "", "items": []}'  
}

workspace_state_file() {
  local ws="${1:-$(ws_root)}"
  local workspace_id="${2:?workspace_id required}"
  printf "%s
" "$ws/memory/runtime/workspace-state/${workspace_id}.json"
}

workspace_slug() {
  local mode="${1:-run}"
  local target="${2:-default}"
  slugify "${mode}-${target}"
}

json_write() {
  local path="$1"
  local payload="$2"
  python3 - "$path" "$payload" <<'PY2'
from pathlib import Path
import json
import sys

path = Path(sys.argv[1])
payload = json.loads(sys.argv[2])
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY2
}

json_ensure() {
  local path="$1"
  local payload="$2"
  python3 - "$path" "$payload" <<'PY2'
from pathlib import Path
import json
import sys
path = Path(sys.argv[1])
payload = json.loads(sys.argv[2])
if not path.exists():
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
PY2
}

ensure_debate_runtime() {
  local ws="${1:-$(ws_root)}"
  ensure_runtime_layout "$ws"
  python3 - "$ws" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import sys

ws = Path(sys.argv[1])
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
defaults = {
    'memory/runtime/debate-policy.json': {
        'generated_at': now,
        'enabled': True,
        'default_required': True,
        'max_rounds': 2,
        'min_argument_roles': 2,
        'required_roles': ['recon', 'exploit', 'evolution'],
        'fast_track_change_types': ['documentation', 'archive', 'report'],
        'high_risk_change_types': ['change-request', 'release', 'kernel', 'exploit', 'auth'],
        'fast_track_task_prefixes': ['docs-', 'readme-', 'archive-'],
        'skip_task_ids': [],
    },
    'memory/runtime/debate-state.json': {
        'generated_at': now,
        'active': {},
        'history': {},
        'summary': {
            'opened': 0,
            'approved': 0,
            'fast_approved': 0,
            'revised': 0,
            'rejected': 0,
            'escalated': 0,
            'archived': 0,
        },
    },
    'memory/runtime/debate-scoreboard.json': {
        'generated_at': now,
        'counts': {
            'opened': 0,
            'judged': 0,
            'approved': 0,
            'fast_approved': 0,
            'revised': 0,
            'rejected': 0,
            'escalated': 0,
            'archived': 0,
            'executed_success_after_approval': 0,
            'high_risk_cases': 0,
            'high_risk_catches': 0,
            'false_veto_count': 0,
        },
        'role_stats': {
            'recon': {'arguments': 0, 'adopted': 0},
            'exploit': {'arguments': 0, 'adopted': 0},
            'evolution': {'arguments': 0, 'adopted': 0},
            'main': {'arguments': 0, 'adopted': 0},
            'heartbeat': {'arguments': 0, 'adopted': 0},
        },
    },
    'memory/runtime/debate-queue.json': {
        'generated_at': now,
        'items': [],
    },
}
for rel, payload in defaults.items():
    path = ws / rel
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2
}

now_utc() {
  date -u +"%Y-%m-%d %H:%M:%S UTC"
}

today_utc() {
  date -u +"%Y-%m-%d"
}

slugify() {
  python3 - "$1" <<'PY2'
import re
import sys
value = sys.argv[1].strip().lower()
value = re.sub(r"[^a-z0-9._-]+", "-", value)
value = re.sub(r"-+", "-", value).strip("-")
print(value or "item")
PY2
}

kernel_state_path() {
  printf '%s\n' "$(controller_ws)/memory/runtime/kernel-state.json"
}

kernel_experiments_path() {
  printf '%s\n' "$(controller_ws)/memory/runtime/kernel-experiments.json"
}

kernel_lkg_path() {
  printf '%s\n' "$(controller_ws)/memory/runtime/kernel-lkg.json"
}

hot_swap_state_path() {
  printf '%s\n' "$(controller_ws)/memory/runtime/hot-swap-state.json"
}


ensure_app_runtime_layout() {
  local ws="${1:-$(ws_root)}"
  ensure_runtime_layout "$ws"
  mkdir -p     "$ws/memory/runtime/app-sessions"     "$ws/memory/runtime/app-devices"     "$ws/memory/runtime/app-proxy"     "$ws/memory/runtime/app-gadget"     "$ws/memory/audit/app"     "$ws/reports/app"     "$ws/scripts/frida-hooks"     "$ws/scripts/frida-gadget-hooks"
}

pick_free_port() {
  python3 - <<'PY2'
import socket
sock = socket.socket()
sock.bind(('127.0.0.1', 0))
print(sock.getsockname()[1])
sock.close()
PY2
}

write_json_merge() {
  local path="$1"
  local payload="$2"
  python3 - "$path" "$payload" <<'PY2'
from pathlib import Path
import json
import sys
path = Path(sys.argv[1])
update = json.loads(sys.argv[2])
current = json.loads(path.read_text(encoding='utf-8')) if path.exists() else {}
current.update(update)
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text(json.dumps(current, ensure_ascii=False, indent=2) + '
', encoding='utf-8')
PY2
}

require_commands() {
  local missing=0
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "[ERROR] 缺少命令: $cmd" >&2
      missing=1
    fi
  done
  return "$missing"
}

session_timestamp() {
  date -u +"%Y%m%d%H%M%S"
}
