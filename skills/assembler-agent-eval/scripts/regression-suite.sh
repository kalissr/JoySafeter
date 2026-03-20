#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

REPORT="$WS/memory/evals/regression-latest.json"
REGISTRY="$WS/memory/runtime/task-registry.json"

python3 - "$REGISTRY" "$REPORT" "$WS" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import subprocess
import sys

registry = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8')).get('tasks', [])
ws = Path(sys.argv[3])
results = []
failures = 0
for task in registry:
    if task.get('execution_mode') != 'nextgen' or not task.get('safe_for_regression'):
        continue
    command = task.get('command')
    proc = subprocess.run(command, cwd=ws, shell=True, capture_output=True, text=True)
    ok = proc.returncode == 0
    if not ok:
        failures += 1
    results.append({
        'id': task['id'],
        'ok': ok,
        'returncode': proc.returncode,
        'stdout': (proc.stdout or '')[:1500],
        'stderr': (proc.stderr or '')[:1500],
    })
payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'failures': failures,
    'results': results,
}
Path(sys.argv[2]).write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
raise SystemExit(1 if failures else 0)
PY2
