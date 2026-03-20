#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

CHANGE_ID=""
MODE="kernel"
CHILD_LABEL="challenger"
SOURCE_WS="$WS"

if [[ $# -gt 0 && "$1" != --* ]]; then
  CHANGE_ID="$1"
  shift
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --child-label) CHILD_LABEL="$2"; shift 2 ;;
    --source-workspace) SOURCE_WS="$2"; shift 2 ;;
    -h|--help)
      echo 'change-sandbox.sh <change-id> [--mode kernel|capability] [--child-label challenger] [--source-workspace <path>]'
      exit 0
      ;;
    *) echo "[ERROR] Unknown argument: $1" >&2; exit 1 ;;
  esac
done

[[ -n "$CHANGE_ID" ]] || { echo "Usage: $0 <change-id>" >&2; exit 1; }

SANDBOX_ROOT="$WS/.sandbox"
OUTDIR="$SANDBOX_ROOT/$CHANGE_ID"
CHILD_WS="$OUTDIR/workspace"
META="$OUTDIR/sandbox.json"

python3 - "$SOURCE_WS" "$OUTDIR" "$CHILD_WS" "$CHANGE_ID" "$MODE" "$CHILD_LABEL" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import shutil
import sys

source_ws = Path(sys.argv[1])
outdir = Path(sys.argv[2])
child_ws = Path(sys.argv[3])
change_id = sys.argv[4]
mode = sys.argv[5]
child_label = sys.argv[6]
now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')

if outdir.exists():
    shutil.rmtree(outdir)
outdir.mkdir(parents=True, exist_ok=True)
ignore = shutil.ignore_patterns('.git', '.sandbox', '__pycache__', '*.pyc')
shutil.copytree(source_ws, child_ws, dirs_exist_ok=True, ignore=ignore)
(outdir / 'logs').mkdir(parents=True, exist_ok=True)
metadata = {
    'generated_at': now,
    'change_id': change_id,
    'mode': mode,
    'child_label': child_label,
    'status': 'prepared',
    'controller_workspace': str(source_ws),
    'child_workspace': str(child_ws),
    'benchmark_file': str(outdir / 'benchmark.json'),
    'diff_report_file': str(outdir / 'diff-report.json'),
    'bootstrap_status_file': str(outdir / 'child-bootstrap-status.json'),
    'log_dir': str(outdir / 'logs'),
}
(outdir / 'sandbox.json').write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
print(json.dumps(metadata, ensure_ascii=False, indent=2))
PY2

bash "$CHILD_WS/scripts/kernel-constitution.sh" --controller-workspace "$WS" --challenger-workspace "$CHILD_WS" >/dev/null 2>&1 || true
cat "$META"
