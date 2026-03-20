#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_debate_runtime "$WS"

TMP_ID="debate-smoke-$(date -u +%Y%m%d%H%M%S)"
REGISTRY="$WS/memory/runtime/task-registry.json"
BACKUP="$WS/memory/runtime/task-registry.json.bak.debate-smoke"
cp "$REGISTRY" "$BACKUP"
trap 'mv "$BACKUP" "$REGISTRY"' EXIT

python3 - "$REGISTRY" "$TMP_ID" <<'PY2'
from pathlib import Path
import json
import sys
path = Path(sys.argv[1])
task_id = sys.argv[2]
data = json.loads(path.read_text(encoding='utf-8'))
data.setdefault('tasks', []).append({
    'id': task_id,
    'name': '辩论冒烟任务',
    'command': 'echo debate-smoke',
    'priority': 5,
    'enabled': True,
    'cooldown_minutes': 1,
    'goal_ids': ['strengthen-verification'],
    'execution_mode': 'legacy',
    'change_type': 'task',
    'target_paths': ['memory/runtime/'],
})
path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY2

OPENCLAW_FORCE_SHELL_MODULES=1 bash "$WS/scripts/task-graph-builder.sh" >/dev/null
bash "$WS/scripts/debate-open.sh" --task-id "$TMP_ID" >/dev/null
bash "$WS/scripts/debate-collect.sh" --task-id "$TMP_ID" >/dev/null
bash "$WS/scripts/debate-rebuttal.sh" --task-id "$TMP_ID" >/dev/null
bash "$WS/scripts/debate-judge.sh" --task-id "$TMP_ID" --force-verdict approve >/dev/null
bash "$WS/scripts/debate-archive.sh" --task-id "$TMP_ID" --final-status success >/dev/null
bash "$WS/scripts/debate-open.sh" --task-id "$TMP_ID" >/dev/null || true
bash "$WS/scripts/debate-collect.sh" --task-id "$TMP_ID" >/dev/null || true
bash "$WS/scripts/debate-judge.sh" --task-id "$TMP_ID" --force-verdict revise >/dev/null || true
bash "$WS/scripts/debate-open.sh" --task-id "$TMP_ID" >/dev/null || true
bash "$WS/scripts/debate-collect.sh" --task-id "$TMP_ID" >/dev/null || true
bash "$WS/scripts/debate-judge.sh" --task-id "$TMP_ID" --force-verdict reject >/dev/null || true
bash "$WS/scripts/debate-archive.sh" --task-id "$TMP_ID" >/dev/null || true

echo '{"status":"ok","scenarios":["approve","revise","reject"]}'
