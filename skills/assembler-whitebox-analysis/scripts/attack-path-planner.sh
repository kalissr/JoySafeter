#!/usr/bin/env bash
set -euo pipefail

PATHS_IN="/root/.openclaw/workspace/memory/runtime/code-paths.json"
OUT_JSON="/root/.openclaw/workspace/memory/runtime/attack-paths.json"
OUT_MD="/root/.openclaw/workspace/memory/runtime/attack-paths.md"
RUNTIME_TARGET=""

usage() {
  cat <<'USAGE'
attack-path-planner.sh — 从静态路径候选生成 exploit hypothesis

用法:
  attack-path-planner.sh [--paths file.json] [--runtime-target URL] [--out-json file] [--out-md file]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --paths) PATHS_IN="$2"; shift 2 ;;
    --runtime-target) RUNTIME_TARGET="$2"; shift 2 ;;
    --out-json) OUT_JSON="$2"; shift 2 ;;
    --out-md) OUT_MD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -f "$PATHS_IN" ]] || { echo "[ERROR] 路径文件不存在: $PATHS_IN" >&2; exit 1; }

python3 - "$PATHS_IN" "$OUT_JSON" "$OUT_MD" "$RUNTIME_TARGET" <<'PY'
from pathlib import Path
import datetime as dt
import json
import sys

paths_in = Path(sys.argv[1])
out_json = Path(sys.argv[2])
out_md = Path(sys.argv[3])
runtime_target = sys.argv[4]
data = json.loads(paths_in.read_text(encoding='utf-8'))
items = data.get('items', [])

planned = []
for item in items:
    domain = item.get('domain', 'logic')
    route = item.get('entrypoint') or {}
    guard_types = item.get('guard_type', [])
    source = item.get('source', {})
    sink = item.get('sink', {})
    required_auth_state = 'unknown'
    if any(g in guard_types for g in ['auth_guard', 'ownership_guard']):
        required_auth_state = 'authenticated_or_scoped'
    elif domain in {'auth', 'authz'}:
        required_auth_state = 'authenticated'
    else:
        required_auth_state = 'unauth_or_unknown'

    if domain == 'injection':
        hypothesis = '构造用户输入到 SQL 执行链，验证是否可触发查询注入、报错回显或数据外带。'
    elif domain == 'xss':
        hypothesis = '将可控输入送入模板/DOM 渲染点，验证是否能在真实浏览器中执行脚本或形成上下文逃逸。'
    elif domain == 'ssrf':
        hypothesis = '构造目标 URL/回调参数，验证服务端是否会代为访问内网、云元数据或攻击者控制地址。'
    elif domain == 'authz':
        hypothesis = '对权限/角色/资源控制接口进行低权限或未授权调用，验证是否存在 scope/ownership 缺失。'
    elif domain == 'file':
        hypothesis = '验证文件写入/上传链是否存在类型校验、路径控制或可执行性缺陷。'
    else:
        hypothesis = '围绕命令执行、业务逻辑或危险函数调用构造最小 PoC，验证是否能形成真实影响。'

    planned.append({
        'candidate_id': item['candidate_id'],
        'domain': domain,
        'target_route': route.get('route', ''),
        'target_method': route.get('method', ''),
        'source_path': item['file'],
        'sink_path': item['file'],
        'source': source,
        'sink': sink,
        'guard_present': item.get('guard_present', False),
        'guard_type': guard_types,
        'required_auth_state': required_auth_state,
        'runtime_target': runtime_target,
        'exploit_hypothesis': hypothesis,
        'attacker_condition': {
            'network_position': 'external',
            'privilege_required': required_auth_state,
            'input_required': source.get('type', 'user-controlled input'),
        },
        'server_condition': {
            'guard_present': item.get('guard_present', False),
            'guard_type': guard_types,
            'deployment_dependency': 'unknown',
        },
        'security_impact': {
            'category': domain,
            'confidence': 'static-hypothesis',
            'notes': '尚未经过 exploitation / visual verification，不能直接进 final report。',
        },
        'evidence_files': item.get('evidence_files', []),
    })

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'source_paths_file': str(paths_in),
    'runtime_target': runtime_target,
    'total': len(planned),
    'items': planned,
}
out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

lines = [
    '# Attack Path Planner',
    '',
    f'- runtime_target: `{runtime_target or "unknown"}`',
    f'- static_candidates: `{len(planned)}`',
    '',
    '| 域 | route | source | sink | guard | exploit hypothesis |',
    '|----|-------|--------|------|-------|--------------------|',
]
for item in planned[:50]:
    lines.append(
        f"| {item['domain']} | `{item['target_method']} {item['target_route']}` | `{item['source'].get('type','')}` | `{item['sink'].get('type','')}` | {', '.join(item['guard_type']) or 'none'} | {item['exploit_hypothesis'][:60]} |"
    )
out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(out_json)
print(out_md)
PY
