#!/usr/bin/env bash
set -euo pipefail

INDEX_IN="/root/.openclaw/workspace/memory/runtime/code-index.json"
OUT="/root/.openclaw/workspace/memory/runtime/code-paths.json"

usage() {
  cat <<'USAGE'
code-path-extract.sh — 从白盒源码索引提取 source/sink/guard 路径候选

用法:
  code-path-extract.sh [--index file.json] [--out file.json]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --index) INDEX_IN="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -f "$INDEX_IN" ]] || { echo "[ERROR] 索引不存在: $INDEX_IN" >&2; exit 1; }

python3 - "$INDEX_IN" "$OUT" <<'PY'
from pathlib import Path
import datetime as dt
import json
import sys

index_in = Path(sys.argv[1])
out = Path(sys.argv[2])
data = json.loads(index_in.read_text(encoding='utf-8'))
items = data.get('items', [])

candidates = []
for item in items:
    routes = item.get('routes', [])
    sources = item.get('sources', [])
    sinks = item.get('sinks', [])
    guards = item.get('guards', [])
    if not sources or not sinks:
        continue
    for sink in sinks:
        nearest_source = min(sources, key=lambda s: abs(s['line'] - sink['line']))
        near_guards = [g for g in guards if abs(g['line'] - sink['line']) <= 80 or abs(g['line'] - nearest_source['line']) <= 80]
        near_routes = [r for r in routes if abs(r['line'] - sink['line']) <= 140 or abs(r['line'] - nearest_source['line']) <= 140]
        route = near_routes[0] if near_routes else None
        sink_type = sink['type']
        if sink_type == 'sql':
            domain = 'injection'
        elif sink_type == 'template_render':
            domain = 'xss'
        elif sink_type == 'http_outbound':
            domain = 'ssrf'
        elif sink_type == 'permission_change':
            domain = 'authz'
        elif sink_type == 'command_exec':
            domain = 'logic'
        elif sink_type == 'file_write':
            domain = 'file'
        else:
            domain = 'logic'
        candidates.append({
            'candidate_id': f"{item['file']}:{nearest_source['line']}:{sink['line']}",
            'file': item['file'],
            'domain': domain,
            'entrypoint': route,
            'source': nearest_source,
            'sink': sink,
            'guards': near_guards,
            'guard_present': bool(near_guards),
            'guard_type': sorted({g['type'] for g in near_guards}),
            'line_distance': abs(nearest_source['line'] - sink['line']),
            'evidence_files': [item['file']],
        })

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'source_index': str(index_in),
    'total': len(candidates),
    'items': candidates,
}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(out)
PY
