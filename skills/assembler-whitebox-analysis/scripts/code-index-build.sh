#!/usr/bin/env bash
set -euo pipefail

REPO=""
OUTDIR="/root/.openclaw/workspace/memory/runtime"
INDEX_OUT=""
SUMMARY_OUT=""

usage() {
  cat <<'USAGE'
code-index-build.sh — 白盒源码索引构建

用法:
  code-index-build.sh --repo /path/to/repo [--outdir DIR]
  code-index-build.sh --repo /path/to/repo --index-out file.json --summary-out file.md
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --outdir) OUTDIR="$2"; shift 2 ;;
    --index-out) INDEX_OUT="$2"; shift 2 ;;
    --summary-out) SUMMARY_OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done

[[ -n "$REPO" ]] || { echo '[ERROR] 必须指定 --repo' >&2; exit 1; }
[[ -d "$REPO" ]] || { echo "[ERROR] repo 不存在: $REPO" >&2; exit 1; }
mkdir -p "$OUTDIR"
[[ -n "$INDEX_OUT" ]] || INDEX_OUT="$OUTDIR/code-index.json"
[[ -n "$SUMMARY_OUT" ]] || SUMMARY_OUT="$OUTDIR/code-index.md"

python3 - "$REPO" "$INDEX_OUT" "$SUMMARY_OUT" <<'PY'
from pathlib import Path
import datetime as dt
import json
import re
import sys

repo = Path(sys.argv[1]).resolve()
index_out = Path(sys.argv[2])
summary_out = Path(sys.argv[3])

EXTS = {'.js', '.jsx', '.ts', '.tsx', '.py', '.go', '.java', '.php', '.rb'}
SKIP_DIRS = {'.git', 'node_modules', 'dist', 'build', '.next', 'vendor', '__pycache__', '.venv', 'venv', 'coverage'}

ROUTE_PATTERNS = [
    ('express', re.compile(r'\b(?:app|router)\.(get|post|put|delete|patch|all)\s*\(\s*["\']([^"\']+)["\']')),
    ('koa', re.compile(r'\brouter\.(get|post|put|delete|patch)\s*\(\s*["\']([^"\']+)["\']')),
    ('fastapi', re.compile(r'@(?:\w+\.)?(get|post|put|delete|patch)\(\s*["\']([^"\']+)["\']')),
    ('flask', re.compile(r'@(?:\w+\.)?route\(\s*["\']([^"\']+)["\']')),
    ('spring', re.compile(r'@(Get|Post|Put|Delete|Patch|Request)Mapping\s*\(([^)]*)\)')),
    ('gin', re.compile(r'\b\w+\.(GET|POST|PUT|DELETE|PATCH)\s*\(\s*["\']([^"\']+)["\']')),
    ('laravel', re.compile(r'Route::(get|post|put|delete|patch|any)\s*\(\s*["\']([^"\']+)["\']')),
    ('django', re.compile(r'\bpath\(\s*["\']([^"\']+)["\']')),
]

SOURCE_PATTERNS = [
    ('req_query', re.compile(r'req\.(query|params|body|headers|cookies)')),
    ('express_request', re.compile(r'request\.(args|get_json|form|values|headers|cookies)')),
    ('python_request', re.compile(r'(?:request|self\.request)\.(GET|POST|data|query_params|headers|COOKIES)')),
    ('php_input', re.compile(r'\$_(?:GET|POST|REQUEST|COOKIE|FILES)')),
    ('go_input', re.compile(r'\b(?:c|ctx)\.(?:Query|Param|PostForm|FormValue|GetHeader)\(')),
    ('js_input', re.compile(r'\b(?:location\.search|document\.cookie|window\.location|URLSearchParams)')),
]

SINK_PATTERNS = [
    ('sql', re.compile(r'\b(?:query|execute|executemany|rawQuery|createQueryBuilder|sequelize\.query|db\.query|jdbcTemplate\.|prepareStatement)\b', re.I)),
    ('command_exec', re.compile(r'\b(?:exec|spawn|system|popen|subprocess\.|Runtime\.getRuntime\(\)\.exec|ProcessBuilder|os\.system)\b')),
    ('http_outbound', re.compile(r'\b(?:fetch|axios\.|requests\.|httpx\.|urllib\.|client\.Do\(|http\.Get\(|HttpClient|RestTemplate|curl_)\b')),
    ('template_render', re.compile(r'\b(?:render|innerHTML|dangerouslySetInnerHTML|Markup\(|Template\(|Response\.Write|echo\s+\$)\b')),
    ('file_write', re.compile(r'\b(?:open\(|writeFile|fs\.writeFile|FileOutputStream|Files\.write|os\.open|fopen\()')),
    ('permission_change', re.compile(r'\b(?:permission|role|grant|revoke|setOwner|setAdmin|assignRole|acl|authorize)\b', re.I)),
]

GUARD_PATTERNS = [
    ('auth_guard', re.compile(r'\b(?:auth|authenticate|authorization|authorize|requireAuth|login_required|IsAuthenticated|middleware\(.*auth)\b', re.I)),
    ('ownership_guard', re.compile(r'\b(?:owner|ownership|sameUser|sameOrg|tenant|scope|resourceId|dashboardUid|projectId)\b', re.I)),
    ('sanitize_guard', re.compile(r'\b(?:sanitize|escape|encode|htmlspecialchars|bleach|validator|safeParse|zod|strip_tags)\b', re.I)),
    ('csrf_guard', re.compile(r'\b(?:csrf|xsrf)\b', re.I)),
]

files = []
for path in repo.rglob('*'):
    if not path.is_file():
        continue
    if path.suffix.lower() not in EXTS:
        continue
    if any(part in SKIP_DIRS for part in path.parts):
        continue
    files.append(path)

result = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'repo_root': str(repo),
    'file_count': len(files),
    'items': [],
    'totals': {'routes': 0, 'sources': 0, 'sinks': 0, 'guards': 0},
}

for path in files:
    rel = str(path.relative_to(repo))
    try:
        text = path.read_text(encoding='utf-8', errors='ignore')
    except Exception:
        continue
    lines = text.splitlines()
    item = {'file': rel, 'routes': [], 'sources': [], 'sinks': [], 'guards': []}
    for idx, line in enumerate(lines, start=1):
        line_s = line.strip()
        if not line_s:
            continue
        for name, pat in ROUTE_PATTERNS:
            m = pat.search(line)
            if m:
                route = m.group(2) if len(m.groups()) >= 2 else m.group(1)
                method = (m.group(1).upper() if len(m.groups()) >= 2 else 'ROUTE')
                if name == 'flask':
                    method = 'ROUTE'
                if name == 'spring':
                    method = f'{m.group(1).upper()}MAPPING'
                    route = m.group(2)
                if name == 'django':
                    method = 'PATH'
                    route = m.group(1)
                item['routes'].append({'framework': name, 'method': method, 'route': route, 'line': idx, 'snippet': line_s[:220]})
        for name, pat in SOURCE_PATTERNS:
            if pat.search(line):
                item['sources'].append({'type': name, 'line': idx, 'snippet': line_s[:220]})
        for name, pat in SINK_PATTERNS:
            if pat.search(line):
                item['sinks'].append({'type': name, 'line': idx, 'snippet': line_s[:220]})
        for name, pat in GUARD_PATTERNS:
            if pat.search(line):
                item['guards'].append({'type': name, 'line': idx, 'snippet': line_s[:220]})
    if item['routes'] or item['sources'] or item['sinks'] or item['guards']:
        result['items'].append(item)
        result['totals']['routes'] += len(item['routes'])
        result['totals']['sources'] += len(item['sources'])
        result['totals']['sinks'] += len(item['sinks'])
        result['totals']['guards'] += len(item['guards'])

index_out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
lines = [
    '# 白盒源码索引',
    '',
    f'- repo_root: `{repo}`',
    f'- 文件数: `{result["file_count"]}`',
    f'- 含信号文件数: `{len(result["items"])}`',
    f'- routes/sources/sinks/guards: `{result["totals"]["routes"]}` / `{result["totals"]["sources"]}` / `{result["totals"]["sinks"]}` / `{result["totals"]["guards"]}`',
    '',
    '## Top Files',
    '',
]
for item in sorted(result['items'], key=lambda x: len(x['routes']) + len(x['sources']) + len(x['sinks']) + len(x['guards']), reverse=True)[:20]:
    lines.append(f'- `{item["file"]}` | routes={len(item["routes"])} sources={len(item["sources"])} sinks={len(item["sinks"])} guards={len(item["guards"])}')
summary_out.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(index_out)
print(summary_out)
PY
