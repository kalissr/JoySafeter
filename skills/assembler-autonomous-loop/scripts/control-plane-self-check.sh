#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$WS/memory/runtime/control-plane-health.json"
AUTO_RESTORE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --auto-restore) AUTO_RESTORE=1; shift ;;
    -h|--help) echo 'control-plane-self-check.sh [--auto-restore]'; exit 0 ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

python3 - "$WS" "$OUT" "$AUTO_RESTORE" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import shutil
import subprocess
import sys

ws = Path(sys.argv[1])
out_path = Path(sys.argv[2])
auto_restore = sys.argv[3] == '1'
now = dt.datetime.now(dt.timezone.utc)

def parse_utc(value):
    if not value:
        return None
    for fmt in ('%Y-%m-%d %H:%M:%S UTC', '%Y-%m-%dT%H:%M:%S.%fZ', '%Y-%m-%dT%H:%M:%SZ'):
        try:
            return dt.datetime.strptime(value, fmt).replace(tzinfo=dt.timezone.utc)
        except ValueError:
            continue
    return None

def syntax_ok(path: Path):
    proc = subprocess.run(['bash', '-n', str(path)], capture_output=True, text=True)
    return proc.returncode == 0, (proc.stderr or proc.stdout or '').strip()

critical_paths = [
    'scripts/autonomous-loop.sh',
    'scripts/code-executor.sh',
    'scripts/release-gate.sh',
    'scripts/refresh-readme.sh',
    'scripts/task-graph-builder.sh',
    'scripts/goal-planner.sh',
    'scripts/evolution-maintenance.sh',
]

script_rows = []
critical_failures = []
restored = []
for rel in critical_paths:
    path = ws / rel
    row = {'path': rel, 'exists': path.exists(), 'status': 'missing', 'notes': '', 'restored_from': ''}
    if not path.exists():
        critical_failures.append(f'critical script missing: {rel}')
        script_rows.append(row)
        continue
    ok, notes = syntax_ok(path)
    if ok:
        row['status'] = 'ok'
        script_rows.append(row)
        continue
    row['status'] = 'syntax_error'
    row['notes'] = notes[:500]
    if auto_restore:
        backups = sorted(path.parent.glob(path.name + '.bak.*'), key=lambda p: p.stat().st_mtime, reverse=True)
        for backup in backups:
            backup_ok, _ = syntax_ok(backup)
            if not backup_ok:
                continue
            shutil.copy2(backup, path)
            ok_after, notes_after = syntax_ok(path)
            if ok_after:
                row['status'] = 'restored'
                row['notes'] = f'restored from {backup.name}'
                row['restored_from'] = backup.name
                restored.append({'path': rel, 'backup': backup.name})
                break
            row['notes'] = notes_after[:500]
    if row['status'] not in {'ok', 'restored'}:
        critical_failures.append(f'critical script invalid: {rel}')
    script_rows.append(row)

queue = json.loads((ws / 'memory/runtime/change-queue.json').read_text(encoding='utf-8')) if (ws / 'memory/runtime/change-queue.json').exists() else {'items': []}
task_state = json.loads((ws / 'memory/runtime/task-state.json').read_text(encoding='utf-8')) if (ws / 'memory/runtime/task-state.json').exists() else {'tasks': {}}
queued = [item for item in queue.get('items', []) if item.get('status') == 'queued']
executed_any = [item for item in queue.get('items', []) if (item.get('result') or {}).get('executed_at')]
oldest_queued_at = min((parse_utc(item.get('created_at', '')) for item in queued), default=None)
latest_progress_at = max((parse_utc((item.get('result') or {}).get('executed_at', '')) for item in executed_any), default=None)
queue_stalled = False
queue_blockers = []
if queued:
    oldest_age_hours = round((now - oldest_queued_at).total_seconds() / 3600.0, 2) if oldest_queued_at else None
    latest_gap_hours = round((now - latest_progress_at).total_seconds() / 3600.0, 2) if latest_progress_at else None
    execute_state = task_state.get('tasks', {}).get('execute-change-queue', {})
    if oldest_age_hours is not None and oldest_age_hours >= 6 and (latest_gap_hours is None or latest_gap_hours >= 4):
        queue_stalled = True
        queue_blockers.append(f'queued changes stale: oldest={oldest_age_hours}h latest_progress={latest_gap_hours if latest_gap_hours is not None else "never"}h')
    if int(execute_state.get('consecutive_failures', 0)) >= 2:
        queue_stalled = True
        queue_blockers.append(f'execute-change-queue failing consecutively: {execute_state.get("consecutive_failures", 0)}')
else:
    oldest_age_hours = None
    latest_gap_hours = None

status = 'ok'
blockers = []
if critical_failures:
    status = 'failed'
    blockers.extend(critical_failures)
elif queue_stalled:
    status = 'degraded'
    blockers.extend(queue_blockers)

payload = {
    'generated_at': now.strftime('%Y-%m-%d %H:%M:%S UTC'),
    'status': status,
    'critical_scripts_ok': not critical_failures,
    'script_checks': script_rows,
    'restored': restored,
    'queue': {
        'queued_count': len(queued),
        'executed_any_count': len(executed_any),
        'stalled': queue_stalled,
        'oldest_queued_hours': oldest_age_hours,
        'latest_progress_gap_hours': latest_gap_hours,
    },
    'blockers': blockers,
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
raise SystemExit(1 if critical_failures else 0)
PY2
