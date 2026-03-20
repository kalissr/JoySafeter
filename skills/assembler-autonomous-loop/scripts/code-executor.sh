#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

QUEUE="$WS/memory/runtime/change-queue.json"
HISTORY="$WS/memory/runtime/core-change-history.json"
TASK_STATE="$WS/memory/runtime/task-state.json"
CHANGE_ID=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --change-id) CHANGE_ID="$2"; shift 2 ;;
    -h|--help) echo "Usage: $0 --change-id <id>"; exit 0 ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done
[[ -n "$CHANGE_ID" ]] || { echo "[ERROR] change-id is required" >&2; exit 1; }

python3 - "$QUEUE" "$CHANGE_ID" "$WS" "$HISTORY" "$TASK_STATE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import shutil
import subprocess
import sys

queue_path = Path(sys.argv[1])
change_id = sys.argv[2]
ws = Path(sys.argv[3])
history_path = Path(sys.argv[4])
task_state_path = Path(sys.argv[5])
data = json.loads(queue_path.read_text(encoding='utf-8'))
item = next((entry for entry in data.get('items', []) if entry.get('id') == change_id), None)
if not item:
    raise SystemExit('change not found')

payload_context = item.get('payload_context', {}) if isinstance(item.get('payload_context', {}), dict) else {}
payload_context_json = payload_context.get('json_file', '')
payload_context_file = payload_context.get('file', '')

kernel_change_type = item.get('kernel_change_type', '')
is_kernel = bool(kernel_change_type)
sandbox_dir = ws / '.sandbox' / (f'core-{change_id}' if is_kernel else change_id)
if sandbox_dir.exists():
    shutil.rmtree(sandbox_dir)
sandbox_dir.mkdir(parents=True, exist_ok=True)

for src in ws.iterdir():
    if src.name in {'.git', '.sandbox'}:
        continue
    dest = sandbox_dir / src.name
    if src.is_dir():
        shutil.copytree(src, dest, dirs_exist_ok=True, ignore=shutil.ignore_patterns('.git', '.sandbox', '__pycache__', '*.pyc'))
    else:
        shutil.copy2(src, dest)


def copy_path(src: Path, dest: Path):
    if src.is_dir():
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(src, dest)
    else:
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest)


def remove_path(path: Path):
    if path.is_dir():
        shutil.rmtree(path)
    elif path.exists():
        path.unlink()


def list_relative_files(root: Path):
    rows = {}
    for path in root.rglob('*'):
        if not path.is_file():
            continue
        rel = path.relative_to(root).as_posix()
        if rel.startswith('.sandbox/') or rel.startswith('.git/'):
            continue
        rows[rel] = path.read_bytes()
    return rows


snapshot_dir = None
manifest = {'paths': []}
if is_kernel:
    snapshot_dir = ws / 'memory' / 'runtime' / 'core-snapshots' / change_id
    before_dir = snapshot_dir / 'before'
    before_dir.mkdir(parents=True, exist_ok=True)
    for rel in item.get('target_paths', []):
        source = ws / rel
        snapshot_target = before_dir / rel
        manifest['paths'].append({'path': rel, 'exists': source.exists(), 'is_dir': source.is_dir()})
        if source.exists():
            copy_path(source, snapshot_target)
    (snapshot_dir / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

before_files = list_relative_files(ws)
run_env = None
if payload_context_json or payload_context_file:
    run_env = dict(__import__('os').environ)
    if payload_context_json:
        run_env['OPENCLAW_PAYLOAD_CONTEXT_JSON'] = payload_context_json
    if payload_context_file:
        run_env['OPENCLAW_PAYLOAD_CONTEXT_FILE'] = payload_context_file
proc = subprocess.run(item['command'], cwd=sandbox_dir, shell=True, capture_output=True, text=True, env=run_env)
after_files = list_relative_files(sandbox_dir)

item['sandbox_dir'] = str(sandbox_dir)
item['status'] = 'executed' if proc.returncode == 0 else 'failed'
item['result'] = {
    'returncode': proc.returncode,
    'stdout': (proc.stdout or '')[:4000],
    'stderr': (proc.stderr or '')[:4000],
    'executed_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'payload_context_used': bool(payload_context_json or payload_context_file),
    'payload_context_file': payload_context_file,
    'payload_context_json': payload_context_json,
    'payload_context_entry_count': int(payload_context.get('entry_count', 0) or 0),
    'payload_context_categories': payload_context.get('category_focus', {}),
    'payload_context_query': payload_context.get('selection_query', ''),
}
if snapshot_dir is not None:
    item['result']['snapshot_dir'] = str(snapshot_dir)

if proc.returncode == 0:
    changed_files = sorted({rel for rel in set(before_files) | set(after_files) if before_files.get(rel) != after_files.get(rel)})

    declared = item.get('target_paths', [])

    def allowed(rel: str) -> bool:
        return any(rel == path.rstrip('/') or rel.startswith(path.rstrip('/') + '/') for path in declared)

    if is_kernel:
        undeclared = [rel for rel in changed_files if not allowed(rel)]
        if undeclared:
            item['status'] = 'failed'
            item['result']['stderr'] = ((item['result'].get('stderr') or '') + '\nundeclared kernel changes: ' + ', '.join(undeclared[:20])).strip()
            data['generated_at'] = item['result']['executed_at']
            queue_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
            raise SystemExit(13)
        paths_to_sync = list(declared)
    else:
        if declared:
            paths_to_sync = [rel for rel in changed_files if allowed(rel)]
            item['result']['ignored_undeclared_changes'] = [rel for rel in changed_files if not allowed(rel)][:50]
        else:
            paths_to_sync = changed_files

    for rel in paths_to_sync:
        src = sandbox_dir / rel
        dest = ws / rel
        if src.exists():
            copy_path(src, dest)
        elif dest.exists():
            remove_path(dest)

    item['result']['synced_to_workspace'] = True
    if not is_kernel:
        item['result']['synced_paths'] = paths_to_sync[:50]
    else:
        history = json.loads(history_path.read_text(encoding='utf-8')) if history_path.exists() else {'generated_at': '', 'items': []}
        history['generated_at'] = item['result']['executed_at']
        latest_eval = {}
        latest_eval_path = ws / 'memory' / 'evals' / 'latest.json'
        if latest_eval_path.exists():
            try:
                latest_eval = json.loads(latest_eval_path.read_text(encoding='utf-8'))
            except Exception:
                latest_eval = {}
        history.setdefault('items', []).append({
            'change_id': change_id,
            'title': item.get('title', change_id),
            'kernel_change_type': kernel_change_type,
            'status': 'applied',
            'snapshot_dir': str(snapshot_dir) if snapshot_dir else '',
            'before_score': float(latest_eval.get('metrics', {}).get('overall_score', 0.0)),
            'after_score': 0.0,
            'executed_at': item['result']['executed_at'],
            'payload_context_used': bool(payload_context_json or payload_context_file),
            'payload_context_file': payload_context_file,
            'payload_context_json': payload_context_json,
            'payload_context_entry_count': int(payload_context.get('entry_count', 0) or 0),
            'payload_context_categories': payload_context.get('category_focus', {}),
        })
        history_path.write_text(json.dumps(history, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

data['generated_at'] = item['result']['executed_at']
queue_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

task_state = json.loads(task_state_path.read_text(encoding='utf-8')) if task_state_path.exists() else {'generated_at': '', 'tasks': {}}
task_state['generated_at'] = item['result']['executed_at']
queue_entry = task_state.setdefault('tasks', {}).setdefault('execute-change-queue', {})
queue_entry['status'] = 'ok' if proc.returncode == 0 else 'failed'
queue_entry['execution_mode'] = 'nextgen'
queue_entry['last_run_at'] = item['result']['executed_at']
queue_entry['last_change_id'] = change_id
if proc.returncode == 0:
    queue_entry['last_success_at'] = item['result']['executed_at']
    queue_entry['consecutive_failures'] = 0
else:
    queue_entry['consecutive_failures'] = int(queue_entry.get('consecutive_failures', 0)) + 1
task_state_path.write_text(json.dumps(task_state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

notes = item.get('notes', '')
category = 'workflowOptimization'
if 'category=' in notes:
    category = notes.split('category=', 1)[1].split('|', 1)[0].strip()
subprocess.run([
    'bash', str(ws / 'scripts' / 'update-proposal-penalties.sh'),
    '--category', category,
    '--event', 'success' if proc.returncode == 0 else 'failure',
    '--change-id', change_id,
], check=False)
print(json.dumps(item, ensure_ascii=False, indent=2))
raise SystemExit(proc.returncode)
PY2
