#!/usr/bin/env bash
# asset-corp-map.sh — 公司主体资产映射与高控股过滤
set -euo pipefail

WS="/root/.openclaw/workspace"
OUTDIR="$WS/memory/assets"
DATE_FMT="$(date '+%Y-%m-%d')"
DATE_TAG="$(date '+%Y%m%d_%H%M%S')"
COMPANY=""
HOLDINGS_FILE=""
TARGETS_FILE=""
MIN_HOLDING="60"
MODE="report"

usage() {
  cat <<USAGE
asset-corp-map.sh — 公司主体资产映射与控股过滤

用法:
  asset-corp-map.sh --company <主体> --holdings-file <csv/tsv>
  asset-corp-map.sh --company <主体> --holdings-file <csv/tsv> --targets-file <csv/tsv>

选项:
  --company <name>         目标主体名称（必填）
  --holdings-file <path>   控股实体清单（必填）
  --targets-file <path>    实体与域名候选映射文件（可选）
  --min-holding <pct>      最低纳入比例，默认 60，规则为 > pct
  --mode <mode>            report|tasks，默认 report
  -o, --outdir <dir>       输出目录
  -h, --help               显示帮助
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --company) COMPANY="$2"; shift 2 ;;
    --holdings-file) HOLDINGS_FILE="$2"; shift 2 ;;
    --targets-file) TARGETS_FILE="$2"; shift 2 ;;
    --min-holding) MIN_HOLDING="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$COMPANY" ]] || { echo "[ERROR] --company 必填"; usage; }
[[ -n "$HOLDINGS_FILE" ]] || { echo "[ERROR] --holdings-file 必填"; usage; }
mkdir -p "$OUTDIR"

slugify() {
  python3 - "$1" <<'PY'
import re,sys
text=sys.argv[1].strip().lower()
text=re.sub(r'[^a-z0-9\u4e00-\u9fff._-]+','-',text)
text=re.sub(r'-+','-',text).strip('-')
print(text or 'company')
PY
}

COMPANY_SLUG="$(slugify "$COMPANY")"
REPORT="$OUTDIR/corp-map-${COMPANY_SLUG}-${DATE_FMT}.md"
TASKS="$OUTDIR/corp-map-${COMPANY_SLUG}-${DATE_TAG}.tasks.txt"

python3 - "$COMPANY" "$HOLDINGS_FILE" "$TARGETS_FILE" "$MIN_HOLDING" "$REPORT" "$TASKS" "$MODE" <<'PY'
from pathlib import Path
import csv
import sys

company, holdings_file, targets_file, min_holding, report, tasks, mode = sys.argv[1:8]
min_holding = float(min_holding)
report = Path(report)
tasks = Path(tasks)

def sniff(line: str) -> str:
    return '\t' if '\t' in line else ','

def load_rows(path_str):
    if not path_str:
        return []
    path = Path(path_str)
    if not path.exists():
        return []
    lines = path.read_text(encoding='utf-8', errors='ignore').splitlines()
    if not lines:
        return []
    reader = csv.reader(lines, delimiter=sniff(lines[0]))
    return [[c.strip() for c in row] for row in reader if row]

holdings_rows = load_rows(holdings_file)
target_rows = load_rows(targets_file)

filtered = []
excluded = []
for row in holdings_rows:
    if len(row) < 2:
        continue
    entity = row[0]
    if entity.lower() in {'entity', '公司', '主体'}:
        continue
    raw_pct = row[1]
    relation = row[2] if len(row) > 2 else ''
    notes = row[3] if len(row) > 3 else ''
    try:
        pct = float(raw_pct.replace('%', '').strip())
    except Exception:
        pct = None
    if pct is not None and pct > min_holding:
        filtered.append((entity, pct, relation, notes))
    else:
        excluded.append((entity, raw_pct, relation, notes))

entity_domains = {}
for row in target_rows:
    if len(row) < 2:
        continue
    entity, domain = row[0], row[1]
    if entity.lower() in {'entity', '公司', '主体'}:
        continue
    entity_domains.setdefault(entity, []).append(domain)

lines = [
    f'# 公司主体资产映射 — {company}',
    '',
    f'- 控股过滤规则: 只纳入持股比例 > {min_holding:.0f}% 的实体',
    f'- 纳入实体数: {len(filtered)}',
    f'- 排除实体数: {len(excluded)}',
    '',
    '## 纳入资产范围的实体',
    '',
]
if filtered:
    for entity, pct, relation, notes in filtered:
        lines.append(f'### {entity}')
        lines.append(f'- 持股比例: {pct}%')
        if relation:
            lines.append(f'- 关系: {relation}')
        if notes:
            lines.append(f'- 备注: {notes}')
        domains = entity_domains.get(entity, [])
        lines.append(f'- 域名候选: {", ".join(domains) if domains else "待补充"}')
        lines.append('')
else:
    lines.append('- 无符合条件的实体')
    lines.append('')

lines.extend(['## 已排除实体', ''])
if excluded:
    for entity, raw_pct, relation, notes in excluded:
        lines.append(f'- {entity} | 持股={raw_pct} | 关系={relation or "-"} | 排除原因: 持股比例不超过阈值或无法确认')
else:
    lines.append('- 无')

report.write_text('\n'.join(lines) + '\n', encoding='utf-8')

if mode == 'tasks':
    task_lines = []
    for entity, pct, relation, notes in filtered:
        for domain in entity_domains.get(entity, []):
            task_lines.append(f'bash /root/.openclaw/workspace/scripts/asset-stack.sh -m snapshot -d {domain} --company "{entity}"')
    tasks.write_text('\n'.join(task_lines) + ('\n' if task_lines else ''), encoding='utf-8')

print(report)
if mode == 'tasks':
    print(tasks)
PY
