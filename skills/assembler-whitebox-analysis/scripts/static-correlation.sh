#!/usr/bin/env bash
set -euo pipefail

REPO=""
AUTH_CANDIDATES=""
OUTDIR=""
RUNTIME_TARGET=""

usage() {
  cat <<'USAGE'
static-correlation.sh — 白盒静动态关联统一入口

用法:
  static-correlation.sh --repo /path/to/repo --auth-candidates auth.json --runtime-target URL --outdir DIR
USAGE
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --auth-candidates) AUTH_CANDIDATES="$2"; shift 2 ;;
    --runtime-target) RUNTIME_TARGET="$2"; shift 2 ;;
    --outdir) OUTDIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -d "$REPO" && -f "$AUTH_CANDIDATES" && -n "$OUTDIR" ]] || { echo '[ERROR] 参数不完整' >&2; exit 1; }
mkdir -p "$OUTDIR"

bash /root/.openclaw/workspace/scripts/code-index-build.sh --repo "$REPO" --index-out "$OUTDIR/code-index.json" --summary-out "$OUTDIR/code-index.md"
bash /root/.openclaw/workspace/scripts/code-path-extract.sh --index "$OUTDIR/code-index.json" --out "$OUTDIR/code-paths.json"
bash /root/.openclaw/workspace/scripts/attack-path-planner.sh --paths "$OUTDIR/code-paths.json" --runtime-target "$RUNTIME_TARGET" --out-json "$OUTDIR/attack-paths.json" --out-md "$OUTDIR/attack-paths.md"
bash /root/.openclaw/workspace/scripts/candidate-correlator.sh --auth-candidates "$AUTH_CANDIDATES" --attack-paths "$OUTDIR/attack-paths.json" --out-json "$OUTDIR/candidate-queue.json" --out-md "$OUTDIR/candidate-queue.md"
echo "$OUTDIR/candidate-queue.json"
