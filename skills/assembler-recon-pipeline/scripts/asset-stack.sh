#!/bin/bash
# asset-stack.sh — 统一资产收集入口 v2.0.0
# 整合 subfinder / resolve / httpx / fofa，支持资产索引与历史差异

set -euo pipefail
[ -f /root/.openclaw/env ] && source /root/.openclaw/env
SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="$(cd "$SCRIPTS_DIR/.." && pwd)"
if [[ -f "$WORKSPACE_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$WORKSPACE_ROOT/.env"
  set +a
fi
VERSION="2.0.0"
OUTDIR="/root/.openclaw/workspace/memory/assets"
DATE_TAG="$(date '+%Y%m%d_%H%M%S')"
DATE_FMT="$(date '+%Y-%m-%d')"
MODE=""
DOMAIN=""
FOFA_SIZE=20
INPUT_FILE=""
FOFA_TEMPLATE="expanded"
COMPANY_HINT=""

usage() {
  cat <<USAGE
asset-stack v${VERSION} — 统一资产收集入口

用法: asset-stack.sh -m <模式> -d <域名> [选项]

模式:
  subfinder   被动子域名枚举
  resolve     对候选子域名做解析确认
  httpx       对域名列表做存活探测
  fofa        FOFA 资产搜索
  snapshot    完整资产快照 (subfinder -> resolve -> httpx -> fofa -> index -> diff)

选项:
  -m, --mode          收集模式 (必填)
  -d, --domain        目标域名 (必填)
  -i, --input         输入文件 (resolve/httpx 模式可用)
  -o, --outdir        输出目录 (默认: ${OUTDIR})
  -s, --size          FOFA 返回条数 (默认: 20)
  --fofa-template     FOFA 模板: basic|expanded (默认: expanded)
  --company           公司或主体提示，用于报告记录
  -h, --help          显示帮助

示例:
  asset-stack.sh -m subfinder -d qixin.com
  asset-stack.sh -m resolve -d qixin.com -i subdomains.txt
  asset-stack.sh -m httpx -d qixin.com -i resolved.txt
  asset-stack.sh -m snapshot -d qixin.com --fofa-template expanded --company "上海合合信息科技股份有限公司"
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -m|--mode) MODE="$2"; shift 2 ;;
    -d|--domain) DOMAIN="$2"; shift 2 ;;
    -i|--input) INPUT_FILE="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -s|--size) FOFA_SIZE="$2"; shift 2 ;;
    --fofa-template) FOFA_TEMPLATE="$2"; shift 2 ;;
    --company) COMPANY_HINT="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$MODE" ]] || { echo "[ERROR] 必须指定模式 (-m)"; usage; }
[[ -n "$DOMAIN" ]] || { echo "[ERROR] 必须指定域名 (-d)"; usage; }
mkdir -p "$OUTDIR"
log() { echo "[$(date '+%H:%M:%S')] $1" >&2; }

resolve_file() {
  python3 - "$1" "$2" <<'PY'
from pathlib import Path
import socket, sys
inp = Path(sys.argv[1])
out = Path(sys.argv[2])
seen = set()
rows = []
if inp.exists():
    for raw in inp.read_text(encoding='utf-8', errors='ignore').splitlines():
        host = raw.strip()
        if not host or host in seen:
            continue
        seen.add(host)
        try:
            infos = socket.getaddrinfo(host, None)
            ips = sorted({item[4][0] for item in infos if item and item[4]})
            if ips:
                rows.append(f"{host}\t{','.join(ips)}")
        except Exception:
            pass
out.write_text('\n'.join(rows) + ('\n' if rows else ''), encoding='utf-8')
print(out)
PY
}

build_fofa_queries() {
  python3 - "$1" "$2" <<'PY'
import sys
from collections import OrderedDict

domain = sys.argv[1]
template = sys.argv[2]
queries = OrderedDict()
queries['domain'] = f'domain="{domain}"'
if template == 'expanded':
    queries['host-suffix'] = f'host=".{domain}"'
    queries['cert'] = f'cert="{domain}"'
    queries['title'] = f'title="{domain}"'
for name, query in queries.items():
    print(f"{name}\t{query}")
PY
}

run_subfinder() {
  local out="$OUTDIR/subfinder_${DOMAIN}_${DATE_TAG}.txt"
  log "开始 subfinder 子域名枚举: $DOMAIN"
  subfinder -d "$DOMAIN" -silent -o "$out" >/dev/null 2>/dev/null || true
  local count=0
  [[ -f "$out" ]] && count=$(wc -l < "$out" 2>/dev/null || echo 0)
  log "发现 ${count} 个子域名 -> $out"
  echo "$out"
}

run_resolve() {
  local src="$1"
  local out="$OUTDIR/resolved_${DOMAIN}_${DATE_TAG}.txt"
  log "开始解析确认: $src"
  resolve_file "$src" "$out" >/dev/null
  local count=0
  [[ -f "$out" ]] && count=$(wc -l < "$out" 2>/dev/null || echo 0)
  log "解析成功 ${count} 个 -> $out"
  echo "$out"
}

run_httpx() {
  local src="$1"
  local out="$OUTDIR/httpx_${DOMAIN}_${DATE_TAG}.txt"
  local targets_tmp
  targets_tmp="$(mktemp)"
  if [[ -f "$src" ]]; then
    awk -F'\t' '{print $1}' "$src" > "$targets_tmp"
  fi
  # 避免 www. 双重前缀：域名已含 www. 时只用原域名，否则同时加 www. 版本
  if echo "$DOMAIN" | grep -q '^www\.'; then
    printf 'https://%s\n' "$DOMAIN" >> "$targets_tmp"
  else
    printf 'https://%s\nhttps://www.%s\n' "$DOMAIN" "$DOMAIN" >> "$targets_tmp"
  fi
  awk 'NF' "$targets_tmp" | awk '!seen[$0]++' > "${targets_tmp}.uniq"
  log "开始 httpx 存活探测"
  httpx -l "${targets_tmp}.uniq" -silent -status-code -title -tech-detect -o "$out" >/dev/null 2>/dev/null || true
  rm -f "$targets_tmp" "${targets_tmp}.uniq"
  local count=0
  [[ -f "$out" ]] && count=$(wc -l < "$out" 2>/dev/null || echo 0)
  log "存活服务 ${count} 个 -> $out"
  echo "$out"
}

run_fofa_bundle() {
  local index_file="$OUTDIR/fofa_bundle_${DOMAIN}_${DATE_TAG}.md"
  local success=0
  log "开始 FOFA 多模板资产搜索 (${FOFA_TEMPLATE})"
  if [[ -z "${FOFA_EMAIL:-}" || -z "${FOFA_KEY:-${FOFO_API_KEY:-}}" ]]; then
    log "[WARN] FOFA_EMAIL / FOFA_KEY 未设置，跳过 FOFA"
    echo "$index_file"
    return 1
  fi
  {
    echo "# FOFA 查询索引"
    echo
    echo "- 域名: $DOMAIN"
    echo "- 模板: $FOFA_TEMPLATE"
    echo
  } > "$index_file"
  while IFS=$'\t' read -r name query; do
    [[ -n "$name" ]] || continue
    echo "## $name" >> "$index_file"
    echo "- 查询: \`$query\`" >> "$index_file"
    set +e
    bash "$SCRIPTS_DIR/asset-fofa.sh" --search "$query" -s "$FOFA_SIZE" -f "host,ip,port,title,protocol,server" -o "$OUTDIR" >/tmp/asset_fofa.$$ 2>&1
    rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
      success=$((success+1))
      latest=$(ls -1t "$OUTDIR"/fofa_search_*.json 2>/dev/null | head -1 || true)
      [[ -n "$latest" ]] && echo "- 输出: \`${latest#$OUTDIR/}\`" >> "$index_file"
    else
      echo "- 状态: failed" >> "$index_file"
    fi
    echo >> "$index_file"
  done < <(build_fofa_queries "$DOMAIN" "$FOFA_TEMPLATE")
  rm -f /tmp/asset_fofa.$$
  log "FOFA 成功模板 ${success} 个 -> $index_file"
  echo "$index_file"
  [[ "$success" -gt 0 ]]
}

build_asset_index() {
  local resolved_file="$1"
  local httpx_file="$2"
  local index_file="$OUTDIR/asset-index-${DOMAIN}-${DATE_FMT}.md"
  python3 - "$DOMAIN" "$resolved_file" "$httpx_file" "$index_file" "$COMPANY_HINT" <<'PY'
from pathlib import Path
import sys

domain, resolved_file, httpx_file, index_file, company = sys.argv[1:6]
resolved = Path(resolved_file)
httpx = Path(httpx_file)
ip_map = {}
if resolved.exists():
    for line in resolved.read_text(encoding='utf-8', errors='ignore').splitlines():
        if '\t' in line:
            host, ips = line.split('\t', 1)
            ip_map[host.strip()] = ips.strip()
rows = []
if httpx.exists():
    for line in httpx.read_text(encoding='utf-8', errors='ignore').splitlines():
        line = line.strip()
        if not line:
            continue
        url = line.split()[0]
        host = url.replace('https://', '').replace('http://', '').split('/')[0]
        rows.append((host, ip_map.get(host, ''), line))
out = Path(index_file)
lines = [f'# 资产索引 — {domain}', '']
if company:
    lines.append(f'- 主体提示: {company}')
lines.extend([
    f'- 解析条目数: {len(ip_map)}',
    f'- 存活条目数: {len(rows)}',
    '',
    '| Host | IP | 存活摘要 |',
    '|------|----|----------|',
])
seen = set()
for host, ips, summary in rows:
    key = (host, summary)
    if key in seen:
        continue
    seen.add(key)
    lines.append(f'| {host} | {ips or "-"} | {summary.replace("|", " /")} |')
out.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(out)
PY
}

build_asset_diff() {
  local current_index="$1"
  local diff_file="$OUTDIR/asset-diff-${DOMAIN}-${DATE_FMT}.md"
  python3 - "$current_index" "$diff_file" <<'PY'
from pathlib import Path
import sys
cur = Path(sys.argv[1])
out = Path(sys.argv[2])
parent = cur.parent
candidates = sorted(parent.glob('asset-index-*.md'), key=lambda p: p.stat().st_mtime, reverse=True)
previous = None
for item in candidates:
    if item != cur:
        previous = item
        break

def load_hosts(path):
    result = set()
    if not path or not path.exists():
        return result
    for line in path.read_text(encoding='utf-8', errors='ignore').splitlines():
        if line.startswith('| ') and not line.startswith('| Host ') and not line.startswith('|------'):
            cols = [c.strip() for c in line.strip('|').split('|')]
            if cols and cols[0]:
                result.add(cols[0])
    return result

cur_hosts = load_hosts(cur)
prev_hosts = load_hosts(previous)
added = sorted(cur_hosts - prev_hosts)
removed = sorted(prev_hosts - cur_hosts)
lines = ['# 资产差异', '']
lines.append(f'- 当前索引: {cur.name}')
lines.append(f'- 对比索引: {previous.name if previous else "无"}')
lines.append('')
lines.append('## 新增 Host')
lines.append('')
lines.extend([f'- {x}' for x in added] or ['- 无'])
lines.append('')
lines.append('## 消失 Host')
lines.append('')
lines.extend([f'- {x}' for x in removed] or ['- 无'])
out.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(out)
PY
}

do_snapshot() {
  log "=== 资产快照开始: $DOMAIN ==="
  local report="$OUTDIR/asset-snapshot-${DOMAIN}-${DATE_FMT}.md"
  local sub_out resolved_out httpx_out index_out diff_out fofa_bundle
  sub_out="$(run_subfinder)"
  resolved_out="$(run_resolve "$sub_out")"
  httpx_out="$(run_httpx "$resolved_out")"
  fofa_bundle="$(run_fofa_bundle || true)"
  index_out="$(build_asset_index "$resolved_out" "$httpx_out")"
  diff_out="$(build_asset_diff "$index_out")"
  local sub_count=0 resolved_count=0 alive_count=0
  [[ -f "$sub_out" ]] && sub_count=$(wc -l < "$sub_out" 2>/dev/null || echo 0)
  [[ -f "$resolved_out" ]] && resolved_count=$(wc -l < "$resolved_out" 2>/dev/null || echo 0)
  [[ -f "$httpx_out" ]] && alive_count=$(wc -l < "$httpx_out" 2>/dev/null || echo 0)
  {
    echo "# 资产快照 — ${DOMAIN}"
    echo
    echo "> 日期: ${DATE_FMT}"
    echo "> 工具: subfinder + resolve + httpx + fofa"
    [[ -n "$COMPANY_HINT" ]] && echo "> 主体提示: ${COMPANY_HINT}"
    echo
    echo "## 1. 子域名枚举"
    echo
    echo "- 文件: \`${sub_out#$OUTDIR/}\`"
    echo "- 数量: ${sub_count}"
    echo
    echo "## 2. 解析确认"
    echo
    echo "- 文件: \`${resolved_out#$OUTDIR/}\`"
    echo "- 数量: ${resolved_count}"
    echo
    echo "## 3. 存活探测"
    echo
    echo "- 文件: \`${httpx_out#$OUTDIR/}\`"
    echo "- 数量: ${alive_count}"
    echo
    echo "## 4. FOFA 资产补充"
    echo
    echo "- 模板索引: \`${fofa_bundle#$OUTDIR/}\`"
    echo
    echo "## 5. 结构化索引"
    echo
    echo "- 资产索引: \`${index_out#$OUTDIR/}\`"
    echo "- 历史差异: \`${diff_out#$OUTDIR/}\`"
    echo
    echo "## 6. 摘要"
    echo
    echo "| 项目 | 数量 |"
    echo "|------|------|"
    echo "| 子域名候选 | ${sub_count} |"
    echo "| 解析成功 | ${resolved_count} |"
    echo "| 存活入口 | ${alive_count} |"
    echo
    echo "---"
    echo "*由 asset-stack v${VERSION} 自动生成*"
  } > "$report"
  log "快照报告: $report"
  log "=== 资产快照完成 ==="
}

case "$MODE" in
  subfinder) run_subfinder ;;
  resolve)
    [[ -n "$INPUT_FILE" ]] || { echo "[ERROR] resolve 模式需要 --input"; exit 1; }
    run_resolve "$INPUT_FILE" ;;
  httpx)
    [[ -n "$INPUT_FILE" ]] || { echo "[ERROR] httpx 模式需要 --input"; exit 1; }
    run_httpx "$INPUT_FILE" ;;
  fofa) run_fofa_bundle ;;
  snapshot) do_snapshot ;;
  *) echo "[ERROR] 未知模式: $MODE"; usage ;;
esac
