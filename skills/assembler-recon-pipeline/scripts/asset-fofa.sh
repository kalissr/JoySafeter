#!/usr/bin/env bash
# asset-fofa.sh — FOFA 官方资产收集入口
# 优先使用: FOFA_EMAIL, FOFA_KEY, FOFA_API_BASE (默认 https://fofa.info)
# 兼容旧变量: FOFO_API_KEY, FOFO_API_BASE

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
if [[ -f "$WORKSPACE_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$WORKSPACE_DIR/.env"
  set +a
fi

BASE_URL="${FOFA_API_BASE:-${FOFO_API_BASE:-https://fofa.info}}"
API_EMAIL="${FOFA_EMAIL:-}"
API_KEY="${FOFA_KEY:-${FOFO_API_KEY:-}}"
OUTDIR_DEFAULT="/root/.openclaw/workspace/memory/assets"
MODE=""
QUERY=""
HOST_QUERY=""
FIELDS="host,ip,port,title,protocol,server"
PAGE=1
SIZE=10
OUTDIR="$OUTDIR_DEFAULT"
DATE_TAG="$(date '+%Y%m%d_%H%M%S')"

usage() {
  cat <<USAGE
asset-fofa.sh — FOFA兼容资产收集脚本

用法:
  asset-fofa.sh --info
  asset-fofa.sh --search '<fofa语法>' [-f host,ip,port,title] [-p 1] [-s 10]
  asset-fofa.sh --host <host>
  asset-fofa.sh --stats '<fofa语法>'

选项:
  --info              查看账号额度信息
  --search QUERY      执行 search/all 查询
  --host HOST         查询 host 详情
  --stats QUERY       执行 search/stats 统计
  -f, --fields LIST   search/all 返回字段，默认: ${FIELDS}
  -p, --page N        页码，默认: 1
  -s, --size N        条数，默认: 10
  -o, --outdir DIR    输出目录，默认: ${OUTDIR_DEFAULT}
  -h, --help          显示帮助

示例:
  asset-fofa.sh --info
  asset-fofa.sh --search 'domain="camscanner.pro"'
  asset-fofa.sh --search 'title="OpenClaw Control"' -f host,ip,title,server -s 5
  asset-fofa.sh --host camscanner.pro
  asset-fofa.sh --stats 'domain="camscanner.pro"'
USAGE
}

if [[ $# -eq 0 ]]; then
  usage
  exit 1
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --info) MODE="info"; shift ;;
    --search) MODE="search"; QUERY="${2:-}"; shift 2 ;;
    --host) MODE="host"; HOST_QUERY="${2:-}"; shift 2 ;;
    --stats) MODE="stats"; QUERY="${2:-}"; shift 2 ;;
    -f|--fields) FIELDS="${2:-}"; shift 2 ;;
    -p|--page) PAGE="${2:-1}"; shift 2 ;;
    -s|--size) SIZE="${2:-10}"; shift 2 ;;
    -o|--outdir) OUTDIR="${2:-$OUTDIR_DEFAULT}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1"; usage; exit 1 ;;
  esac
done

if [[ -z "$API_EMAIL" || -z "$API_KEY" ]]; then
  echo "[ERROR] FOFA_EMAIL / FOFA_KEY 未设置"
  exit 1
fi

mkdir -p "$OUTDIR"

urlencode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

qbase64() {
  python3 -c 'import sys,base64; print(base64.b64encode(sys.argv[1].encode()).decode())' "$1"
}

request_json() {
  python3 - <<'PY' "$1" "$2"
import json,sys,requests
url=sys.argv[1]
outfile=sys.argv[2]
r=requests.get(url,timeout=60)
r.raise_for_status()
open(outfile,'w',encoding='utf-8').write(r.text)
print(outfile)
PY
}

case "$MODE" in
  info)
    OUTFILE="$OUTDIR/fofa_info_${DATE_TAG}.json"
    URL="$BASE_URL/api/v1/info/my?email=$(urlencode "$API_EMAIL")&key=$(urlencode "$API_KEY")"
    request_json "$URL" "$OUTFILE" >/dev/null
    python3 - <<'PY' "$OUTFILE"
import json,sys
obj=json.load(open(sys.argv[1],encoding='utf-8'))
print(f"账号: {obj.get('username')} / {obj.get('email')}")
print(f"剩余查询次数: {obj.get('remain_api_query')}")
print(f"剩余数据条数: {obj.get('remain_api_data')}")
print(f"VIP: {obj.get('isvip')} (level {obj.get('vip_level')})")
print(f"原始输出: {sys.argv[1]}")
PY
    ;;
  search)
    [[ -n "$QUERY" ]] || { echo "[ERROR] --search 需要查询语句"; exit 1; }
    QB64="$(qbase64 "$QUERY")"
    OUTFILE="$OUTDIR/fofa_search_${DATE_TAG}.json"
    URL="$BASE_URL/api/v1/search/all?email=$(urlencode "$API_EMAIL")&key=$(urlencode "$API_KEY")&qbase64=$QB64&page=$PAGE&size=$SIZE&fields=$(urlencode "$FIELDS")"
    request_json "$URL" "$OUTFILE" >/dev/null
    python3 - <<'PY' "$OUTFILE"
import json,sys
obj=json.load(open(sys.argv[1],encoding='utf-8'))
fields=['host','ip','port','title','protocol','server']
print(f"query: {obj.get('query')}")
print(f"size: {obj.get('size')} page: {obj.get('page')}")
for row in obj.get('results',[]):
    print(' | '.join(map(lambda x: '' if x is None else str(x), row)))
print(f"原始输出: {sys.argv[1]}")
PY
    ;;
  host)
    [[ -n "$HOST_QUERY" ]] || { echo "[ERROR] --host 需要 host"; exit 1; }
    OUTFILE="$OUTDIR/fofa_host_${DATE_TAG}.json"
    URL="$BASE_URL/api/v1/host/$(urlencode "$HOST_QUERY")?email=$(urlencode "$API_EMAIL")&key=$(urlencode "$API_KEY")"
    request_json "$URL" "$OUTFILE" >/dev/null
    python3 - <<'PY' "$OUTFILE"
import json,sys
obj=json.load(open(sys.argv[1],encoding='utf-8'))
print(json.dumps(obj,ensure_ascii=False,indent=2)[:3000])
print(f"原始输出: {sys.argv[1]}")
PY
    ;;
  stats)
    [[ -n "$QUERY" ]] || { echo "[ERROR] --stats 需要查询语句"; exit 1; }
    QB64="$(qbase64 "$QUERY")"
    OUTFILE="$OUTDIR/fofa_stats_${DATE_TAG}.json"
    URL="$BASE_URL/api/v1/search/stats?email=$(urlencode "$API_EMAIL")&key=$(urlencode "$API_KEY")&qbase64=$QB64"
    request_json "$URL" "$OUTFILE" >/dev/null
    python3 - <<'PY' "$OUTFILE"
import json,sys
obj=json.load(open(sys.argv[1],encoding='utf-8'))
print(json.dumps(obj,ensure_ascii=False,indent=2)[:3000])
print(f"原始输出: {sys.argv[1]}")
PY
    ;;
  *)
    echo "[ERROR] 未指定有效模式"
    usage
    exit 1
    ;;
esac
