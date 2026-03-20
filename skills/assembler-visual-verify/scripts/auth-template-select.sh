#!/usr/bin/env bash
set -euo pipefail

WS="${OPENCLAW_WORKSPACE:-/root/.openclaw/workspace}"
VERIFY_JS="$WS/scripts/visual-verify.js"
RUNTIME_DIR="$WS/memory/runtime"
TEMPLATE_DIR="$RUNTIME_DIR/auth-templates"
ACTIVE_TEMPLATE="$RUNTIME_DIR/visual-auth-template.json"
DEFAULT_TEMPLATE="openclaw-control"

usage() {
  cat <<'USAGE'
auth-template-select.sh — 认证态模板管理器

用法:
  auth-template-select.sh list
  auth-template-select.sh show-current
  auth-template-select.sh show --template openclaw-control
  auth-template-select.sh activate --template generic-web-login
  auth-template-select.sh export --template generic-web-login --output /tmp/generic.json
  auth-template-select.sh clone --template generic-web-login --name my-target
  auth-template-select.sh set --template my-target --field login.url --value https://target.example/login
  auth-template-select.sh set --template my-target --field login.enabled --json-value true

说明:
  - 模板库目录: memory/runtime/auth-templates/
  - 当前激活模板: memory/runtime/visual-auth-template.json
  - clone 会在模板库中创建一个新的目标专用模板
  - set 支持点路径，如 login.url / headers.Authorization / login.steps[0].selector
USAGE
}

log() { echo "[auth-template-select] $*"; }

require_node() {
  command -v node >/dev/null 2>&1 || { echo '[ERROR] node 未安装' >&2; exit 2; }
  [[ -f "$VERIFY_JS" ]] || { echo "[ERROR] visual-verify.js 不存在: $VERIFY_JS" >&2; exit 2; }
}

ensure_library() {
  require_node
  mkdir -p "$RUNTIME_DIR"
  local tmp
  tmp="$(mktemp "$RUNTIME_DIR/auth-template-bootstrap-XXXXXX.json")"
  node "$VERIFY_JS" --template "$DEFAULT_TEMPLATE" --write-auth-template "$tmp" >/dev/null
  rm -f "$tmp"
}

template_path() {
  local template_name="$1"
  echo "$TEMPLATE_DIR/$template_name.json"
}

require_template() {
  local template_name="$1"
  local template_path
  template_path="$(template_path "$template_name")"
  [[ -f "$template_path" ]] || { echo "[ERROR] 模板不存在: $template_name" >&2; exit 1; }
}

list_templates() {
  ensure_library
  python3 - "$TEMPLATE_DIR" "$ACTIVE_TEMPLATE" <<'PY2'
from pathlib import Path
import json
import sys

template_dir = Path(sys.argv[1])
active_path = Path(sys.argv[2])
active = None
if active_path.exists():
    try:
        active = json.loads(active_path.read_text(encoding='utf-8'))
    except Exception:
        active = None
for path in sorted(template_dir.glob('*.json')):
    marker = ' '
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
        if active is not None and data == active:
            marker = '*'
        desc = data.get('description', '')
    except Exception:
        desc = 'invalid json'
    print(f'{marker} {path.stem}\t{desc}')
PY2
}

show_template() {
  ensure_library
  local template_name="$1"
  local template_file
  template_file="$(template_path "$template_name")"
  require_template "$template_name"
  python3 -m json.tool "$template_file"
}

show_current() {
  ensure_library
  python3 - "$ACTIVE_TEMPLATE" "$TEMPLATE_DIR" <<'PY2'
from pathlib import Path
import json
import sys

active_path = Path(sys.argv[1])
template_dir = Path(sys.argv[2])
if not active_path.exists():
    print('active_template: <missing>')
    raise SystemExit(1)
active = json.loads(active_path.read_text(encoding='utf-8'))
matched = None
for path in sorted(template_dir.glob('*.json')):
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except Exception:
        continue
    if data == active:
        matched = path.stem
        break
print(f'active_template_path: {active_path}')
print(f'active_template_name: {matched or "custom"}')
print(f'description: {active.get("description", "")}')
print(json.dumps(active, ensure_ascii=False, indent=2))
PY2
}

activate_template() {
  local template_name="$1"
  ensure_library
  local template_file
  template_file="$(template_path "$template_name")"
  require_template "$template_name"
  cp "$template_file" "$ACTIVE_TEMPLATE"
  log "已激活模板: $template_name -> $ACTIVE_TEMPLATE"
}

export_template() {
  local template_name="$1"
  local output_path="$2"
  ensure_library
  local template_file
  template_file="$(template_path "$template_name")"
  require_template "$template_name"
  mkdir -p "$(dirname "$output_path")"
  cp "$template_file" "$output_path"
  log "已导出模板: $template_name -> $output_path"
}

clone_template() {
  local source_name="$1"
  local target_name="$2"
  ensure_library
  local source_file target_file
  source_file="$(template_path "$source_name")"
  target_file="$(template_path "$target_name")"
  require_template "$source_name"
  [[ ! -f "$target_file" ]] || { echo "[ERROR] 目标模板已存在: $target_name" >&2; exit 1; }
  cp "$source_file" "$target_file"
  log "已克隆模板: $source_name -> $target_name"
}

set_template_field() {
  local template_name="$1"
  local field_path="$2"
  local value_mode="$3"
  local raw_value="$4"
  ensure_library
  local template_file
  template_file="$(template_path "$template_name")"
  require_template "$template_name"
  python3 - "$template_file" "$field_path" "$value_mode" "$raw_value" <<'PY2'
from pathlib import Path
import json
import re
import sys

path = Path(sys.argv[1])
field_path = sys.argv[2]
value_mode = sys.argv[3]
raw_value = sys.argv[4]

def parse_segments(expr: str):
    parts = []
    for chunk in expr.split('.'):
        while True:
            m = re.match(r'^([^\[]+)(\[(\d+)\])?(.*)$', chunk)
            if not m:
                break
            key, _, idx, rest = m.groups()
            if key:
                parts.append(key)
            if idx is not None:
                parts.append(int(idx))
            if not rest:
                break
            chunk = rest
    return parts

def ensure_container(parent, key, next_part):
    if isinstance(key, int):
        while len(parent) <= key:
            parent.append([] if isinstance(next_part, int) else {})
        if parent[key] is None:
            parent[key] = [] if isinstance(next_part, int) else {}
        return parent[key]
    if key not in parent or parent[key] is None:
        parent[key] = [] if isinstance(next_part, int) else {}
    return parent[key]

data = json.loads(path.read_text(encoding='utf-8'))
segments = parse_segments(field_path)
if not segments:
    raise SystemExit('empty field path')
if value_mode == 'json':
    value = json.loads(raw_value)
else:
    value = raw_value
cursor = data
for i, part in enumerate(segments[:-1]):
    next_part = segments[i + 1]
    if isinstance(part, int):
        if not isinstance(cursor, list):
            raise SystemExit(f'path segment requires list: {part}')
        cursor = ensure_container(cursor, part, next_part)
    else:
        if not isinstance(cursor, dict):
            raise SystemExit(f'path segment requires object: {part}')
        cursor = ensure_container(cursor, part, next_part)
last = segments[-1]
if isinstance(last, int):
    if not isinstance(cursor, list):
        raise SystemExit(f'final segment requires list: {last}')
    while len(cursor) <= last:
        cursor.append(None)
    cursor[last] = value
else:
    if not isinstance(cursor, dict):
        raise SystemExit(f'final segment requires object: {last}')
    cursor[last] = value
path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(path)
PY2
  log "已更新模板字段: $template_name :: $field_path"
}

COMMAND="${1:-}"
shift || true

case "$COMMAND" in
  list)
    list_templates
    ;;
  show-current)
    show_current
    ;;
  show)
    TEMPLATE_NAME=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --template) TEMPLATE_NAME="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
      esac
    done
    [[ -n "$TEMPLATE_NAME" ]] || { echo '[ERROR] show 需要 --template' >&2; exit 1; }
    show_template "$TEMPLATE_NAME"
    ;;
  activate)
    TEMPLATE_NAME=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --template) TEMPLATE_NAME="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
      esac
    done
    [[ -n "$TEMPLATE_NAME" ]] || { echo '[ERROR] activate 需要 --template' >&2; exit 1; }
    activate_template "$TEMPLATE_NAME"
    ;;
  export)
    TEMPLATE_NAME=""
    OUTPUT_PATH=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --template) TEMPLATE_NAME="$2"; shift 2 ;;
        --output) OUTPUT_PATH="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
      esac
    done
    [[ -n "$TEMPLATE_NAME" && -n "$OUTPUT_PATH" ]] || { echo '[ERROR] export 需要 --template 和 --output' >&2; exit 1; }
    export_template "$TEMPLATE_NAME" "$OUTPUT_PATH"
    ;;
  clone)
    TEMPLATE_NAME=""
    TARGET_NAME=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --template) TEMPLATE_NAME="$2"; shift 2 ;;
        --name) TARGET_NAME="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
      esac
    done
    [[ -n "$TEMPLATE_NAME" && -n "$TARGET_NAME" ]] || { echo '[ERROR] clone 需要 --template 和 --name' >&2; exit 1; }
    clone_template "$TEMPLATE_NAME" "$TARGET_NAME"
    ;;
  set)
    TEMPLATE_NAME=""
    FIELD_PATH=""
    VALUE_MODE=""
    RAW_VALUE=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --template) TEMPLATE_NAME="$2"; shift 2 ;;
        --field) FIELD_PATH="$2"; shift 2 ;;
        --value) VALUE_MODE="string"; RAW_VALUE="$2"; shift 2 ;;
        --json-value) VALUE_MODE="json"; RAW_VALUE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
      esac
    done
    [[ -n "$TEMPLATE_NAME" && -n "$FIELD_PATH" && -n "$VALUE_MODE" ]] || { echo '[ERROR] set 需要 --template --field 和 --value/--json-value' >&2; exit 1; }
    set_template_field "$TEMPLATE_NAME" "$FIELD_PATH" "$VALUE_MODE" "$RAW_VALUE"
    ;;
  -h|--help|help|"")
    usage
    ;;
  *)
    echo "[ERROR] 未知命令: $COMMAND" >&2
    usage >&2
    exit 1
    ;;
esac
