#!/usr/bin/env bash
# finding-verifier.sh — 扫描结果二次浏览器验证，过滤假阳性
# 读取 nuclei/afrog/auth-regression 的输出，用 visual-verify.js 逐条验证
set -euo pipefail

VERSION="1.2.0"
WS="${OPENCLAW_WORKSPACE:-/root/.openclaw/workspace}"
VERIFY_JS="$WS/scripts/visual-verify.js"
SCAN_DIR="$WS/memory/scans"
RECON_DIR="$WS/memory/recon"
DEFAULT_AUTH_STATE="$WS/memory/runtime/visual-auth-template.json"
OUTDIR=""
INPUT=""
MODE="auto"
COOKIE="${OPENCLAW_COOKIE:-}"
COOKIE_FILE="${OPENCLAW_COOKIE_FILE:-}"
AUTH_STATE="${OPENCLAW_AUTH_STATE:-}"

log() { echo "[finding-verifier] $(date -u '+%H:%M:%S') $*"; }

usage() {
  cat <<'USAGE'
finding-verifier.sh — 扫描结果二次浏览器验证

用法:
  finding-verifier.sh --input /path/to/nuclei_output.txt
  finding-verifier.sh --scan-dir /path/to/recon/dir    # 自动找最新扫描结果
  finding-verifier.sh --input findings.txt --cookie "session=abc123"
  finding-verifier.sh --input findings.txt --cookie-file cookies.json
  finding-verifier.sh --input findings.txt --auth-state auth-state.json

默认行为:
  - 若未显式传参，会自动读取 OPENCLAW_COOKIE / OPENCLAW_COOKIE_FILE / OPENCLAW_AUTH_STATE
  - 若 workspace 中存在 memory/runtime/visual-auth-template.json，也会自动作为 auth-state 使用

功能:
  1. 解析扫描工具输出（nuclei/afrog/auth-regression）
  2. 对每条发现启动 Chromium 渲染验证
  3. 区分：确认漏洞 / 假阳性 / 待定
  4. 输出过滤后的报告，只保留确认的发现
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --input) INPUT="$2"; shift 2 ;;
    --scan-dir) SCAN_DIR="$2"; MODE="scan-dir"; shift 2 ;;
    --recon-dir) RECON_DIR="$2"; MODE="recon-dir"; shift 2 ;;
    --output) OUTDIR="$2"; shift 2 ;;
    --cookie) COOKIE="$2"; shift 2 ;;
    --cookie-file) COOKIE_FILE="$2"; shift 2 ;;
    --auth-state) AUTH_STATE="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

if [[ -z "$AUTH_STATE" && -f "$DEFAULT_AUTH_STATE" ]]; then
  AUTH_STATE="$DEFAULT_AUTH_STATE"
fi

if [[ -z "$INPUT" && "$MODE" == "auto" ]]; then
  INPUT=$(ls -1t "$SCAN_DIR"/nuclei_*.txt "$SCAN_DIR"/afrog_*.txt 2>/dev/null | head -1 || true)
  [[ -z "$INPUT" ]] && { log "未找到扫描结果文件"; exit 1; }
fi

if [[ "$MODE" == "scan-dir" || "$MODE" == "recon-dir" ]]; then
  dir="$SCAN_DIR"
  [[ "$MODE" == "recon-dir" ]] && dir="$RECON_DIR"
  INPUT=$(find "$dir" -name "nuclei_*.txt" -o -name "afrog_*.txt" -o -name "auth_result_*.txt" 2>/dev/null | sort -r | head -1 || true)
  [[ -z "$INPUT" ]] && { log "在 $dir 中未找到扫描结果"; exit 1; }
fi

[[ -z "$OUTDIR" ]] && OUTDIR="$(dirname "$INPUT")"
mkdir -p "$OUTDIR"

TIMESTAMP=$(date -u '+%Y%m%d_%H%M%S')
VERIFIED_REPORT="$OUTDIR/verified-findings-${TIMESTAMP}.md"
VERIFIED_JSON="$OUTDIR/verified-findings-${TIMESTAMP}.json"

log "输入: $INPUT"
log "输出: $OUTDIR"
[[ -n "$AUTH_STATE" ]] && log "认证态: $AUTH_STATE"
[[ -n "$COOKIE_FILE" ]] && log "cookie-file: $COOKIE_FILE"

if ! command -v node >/dev/null 2>&1; then
  log "ERROR: node 未安装"
  exit 2
fi

if [[ ! -f "$VERIFY_JS" ]]; then
  log "ERROR: visual-verify.js 不存在"
  exit 2
fi

if [[ -n "$COOKIE_FILE" && ! -f "$COOKIE_FILE" ]]; then
  log "ERROR: cookie-file 不存在: $COOKIE_FILE"
  exit 2
fi

if [[ -n "$AUTH_STATE" && ! -f "$AUTH_STATE" ]]; then
  log "ERROR: auth-state 不存在: $AUTH_STATE"
  exit 2
fi

log "启动批量浏览器验证..."
verify_output="$OUTDIR/visual-verify-batch-${TIMESTAMP}.json"
verify_cmd=(
  node "$VERIFY_JS"
  --findings "$INPUT"
  --batch
  --output "$verify_output"
)
[[ -n "$COOKIE" ]] && verify_cmd+=(--cookie "$COOKIE")
[[ -n "$COOKIE_FILE" ]] && verify_cmd+=(--cookie-file "$COOKIE_FILE")
[[ -n "$AUTH_STATE" ]] && verify_cmd+=(--auth-state "$AUTH_STATE")

"${verify_cmd[@]}" 2>&1 | tee "$OUTDIR/verify-log-${TIMESTAMP}.txt"

if [[ ! -f "$verify_output" ]]; then
  log "验证输出文件未生成"
  exit 1
fi

python3 - "$verify_output" "$VERIFIED_REPORT" "$VERIFIED_JSON" <<'PY2'
from pathlib import Path
import json
import sys

verify_path = Path(sys.argv[1])
report_path = Path(sys.argv[2])
json_path = Path(sys.argv[3])

data = json.loads(verify_path.read_text(encoding='utf-8'))
results = data.get('results', [])

confirmed = [r for r in results if r.get('verified') and not r.get('false_positive')]
fps = [r for r in results if r.get('false_positive')]
uncertain = [r for r in results if not r.get('verified') and not r.get('false_positive')]

lines = [
    '# 扫描结果二次验证报告',
    '',
    f'> 生成时间: {data.get("generated_at", "unknown")}',
    f'> 总发现: {data["total"]} | 确认: {len(confirmed)} | 假阳性: {len(fps)} | 待定: {len(uncertain)}',
    '',
]

if confirmed:
    lines.append('## 🔴 确认的漏洞')
    lines.append('')
    for r in confirmed:
        lines.append(f'- **{r.get("url", "unknown")}**')
        lines.append(f'  - 类型: {r.get("type", "unknown")}')
        lines.append(f'  - 置信度: {r.get("confidence", 0)}%')
        lines.append(f'  - 详情: {r.get("details", "")}')
        if r.get('screenshot'):
            lines.append(f'  - 截图: `{r["screenshot"]}`')
        lines.append('')

if fps:
    lines.append('## 🟡 假阳性（已过滤）')
    lines.append('')
    for r in fps:
        lines.append(f'- ~~{r.get("url", "unknown")}~~')
        lines.append(f'  - 原始发现: {r.get("originalFinding", "")[:120]}')
        lines.append(f'  - 排除原因: {r.get("details", "")}')
        lines.append('')

if uncertain:
    lines.append('## ⚪ 待人工确认')
    lines.append('')
    for r in uncertain:
        lines.append(f'- {r.get("url", "unknown")}')
        lines.append(f'  - 置信度: {r.get("confidence", 0)}%')
        lines.append(f'  - 说明: {r.get("details", "")}')
        if r.get('screenshot'):
            lines.append(f'  - 截图: `{r["screenshot"]}`')
        lines.append('')

lines.append('---')
lines.append('')
fp_rate = round(len(fps) / max(data['total'], 1) * 100, 1)
lines.append(f'假阳性率: {fp_rate}%')
if fp_rate > 30:
    lines.append(f'⚠️ 假阳性率偏高({fp_rate}%)，建议检查扫描配置')

report_path.write_text('\n'.join(lines) + '\n', encoding='utf-8')

output = {
    'generated_at': data.get('generated_at'),
    'total': data['total'],
    'confirmed_count': len(confirmed),
    'false_positive_count': len(fps),
    'uncertain_count': len(uncertain),
    'false_positive_rate': fp_rate,
    'confirmed': confirmed,
    'false_positives': fps,
    'uncertain': uncertain,
}
json_path.write_text(json.dumps(output, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

print(f'确认: {len(confirmed)} | 假阳性: {len(fps)} | 待定: {len(uncertain)} | FP率: {fp_rate}%')
PY2

log "✅ 验证报告: $VERIFIED_REPORT"
log "✅ 结构化结果: $VERIFIED_JSON"
