#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
REGISTRY="$WS/memory/runtime/task-registry.json"
TASK_ID=""
JSON_OUT=""

usage() {
  cat <<'USAGE'
diagnose-failure.sh — 统一故障诊断器

用法:
  scripts/diagnose-failure.sh --task learning-hunt [--json-out /tmp/diag.json]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task) TASK_ID="$2"; shift 2 ;;
    --json-out) JSON_OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1"; usage; exit 1 ;;
  esac
done

if [[ -z "$TASK_ID" ]]; then
  echo "[ERROR] 必须提供 --task"
  usage
  exit 1
fi

python3 - "$WS" "$REGISTRY" "$TASK_ID" "$JSON_OUT" <<'PY'
from pathlib import Path
import datetime as dt
import glob
import json
import shutil
import sys

ws = Path(sys.argv[1])
registry_path = Path(sys.argv[2])
task_id = sys.argv[3]
json_out = sys.argv[4]
registry = json.loads(registry_path.read_text(encoding='utf-8'))
task = next((item for item in registry['tasks'] if item['id'] == task_id), None)
if not task:
    raise SystemExit(f'[ERROR] 未找到任务: {task_id}')

now = dt.datetime.now(dt.timezone.utc)
script_path = ws / task['script']
required = task.get('required_commands', [])
missing = [cmd for cmd in required if shutil.which(cmd) is None]
outputs = []
for pattern in task.get('output_globs', []):
    for match in glob.glob(str(ws / pattern)):
        path = Path(match)
        if path.is_file():
            outputs.append(path)
outputs = sorted(outputs, key=lambda p: p.stat().st_mtime, reverse=True)
latest = outputs[0] if outputs else None
freshness_hours = int(task.get('freshness_hours', 24))
markers = task.get('success_markers', [])
result = {
    'task': task_id,
    'name': task.get('name', task_id),
    'script': task['script'],
    'command': task['command'],
    'required_commands': required,
    'missing_commands': missing,
    'anomaly_type': 'none',
    'status': 'ok',
    'root_cause': '任务状态正常',
    'suggested_action': '无需修复',
    'latest_output': str(latest.relative_to(ws)) if latest else '',
    'latest_output_age_hours': None,
}

if not script_path.exists():
    result.update({
        'anomaly_type': 'script_missing',
        'status': 'blocked',
        'root_cause': f'脚本缺失: {task["script"]}',
        'suggested_action': '恢复脚本文件后再执行自治修复',
    })
elif missing:
    result.update({
        'anomaly_type': 'dependency_missing',
        'status': 'repairable',
        'root_cause': '缺少运行所需命令: ' + ', '.join(missing),
        'suggested_action': '先执行 ensure-tools 安装缺失能力，再重新运行任务',
    })
elif latest is None:
    result.update({
        'anomaly_type': 'task_never_ran',
        'status': 'repairable',
        'root_cause': '未找到任务产出文件，任务可能从未成功运行',
        'suggested_action': '直接执行任务脚本并验证产出是否生成',
    })
else:
    age_hours = round((now - dt.datetime.fromtimestamp(latest.stat().st_mtime, tz=dt.timezone.utc)).total_seconds() / 3600, 2)
    result['latest_output_age_hours'] = age_hours
    text = latest.read_text(encoding='utf-8', errors='ignore')[:12000]
    if age_hours > freshness_hours:
        result.update({
            'anomaly_type': 'task_stale',
            'status': 'repairable',
            'root_cause': f'最近产出已超过新鲜度阈值 {freshness_hours} 小时',
            'suggested_action': '重新运行任务并确认产出时间刷新',
        })
    elif any(token in text for token in ['Traceback', '[ERROR]', 'command not found', 'No such file or directory']):
        result.update({
            'anomaly_type': 'output_abnormal',
            'status': 'repairable',
            'root_cause': f'最新产出 `{latest.name}` 中出现显式错误信号',
            'suggested_action': '重新执行任务并检查脚本/依赖是否变化',
        })
    elif markers and not any(marker in text for marker in markers):
        result.update({
            'anomaly_type': 'verification_uncertain',
            'status': 'repairable',
            'root_cause': '任务有产出，但缺少预期成功标记',
            'suggested_action': '重新执行并通过 verify-task 做统一验证',
        })

render = json.dumps(result, ensure_ascii=False, indent=2)
print(render)
if json_out:
    Path(json_out).write_text(render + '\n', encoding='utf-8')
PY
