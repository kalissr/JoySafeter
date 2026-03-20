#!/usr/bin/env bash
set -euo pipefail

TASK_FILE=""
WS="${OPENCLAW_WORKSPACE:-/root/.openclaw/workspace}"
OUTBOX="$WS/message-bus/outbox/exploit"

usage() {
  cat <<'USAGE'
validate-whitebox-card.sh --task-file <message-bus/inbox/exploit/task.json>
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-file) TASK_FILE="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -n "$TASK_FILE" && -f "$TASK_FILE" ]] || { echo '[ERROR] task file required' >&2; exit 1; }
mkdir -p "$OUTBOX"

python3 - "$TASK_FILE" "$OUTBOX" <<'PY'
from __future__ import annotations
from pathlib import Path
import datetime as dt
import json
import subprocess
import sys
from urllib.parse import urlparse

msg_path = Path(sys.argv[1])
outbox = Path(sys.argv[2])
msg = json.loads(msg_path.read_text(encoding='utf-8'))
payload = msg.get('payload', {})
ws = Path('/root/.openclaw/workspace')
visual = ws / 'scripts' / 'visual-verify.js'
queue_file = ws / 'memory' / 'runtime' / 'whitebox-followup-queue.json'
bus = ws / 'message-bus'
recon_inbox = bus / 'inbox' / 'recon'
recon_outbox = bus / 'outbox' / 'exploit'
recon_inbox.mkdir(parents=True, exist_ok=True)
recon_outbox.mkdir(parents=True, exist_ok=True)

task_id = msg.get('task_id', msg_path.stem)
family = payload.get('family', 'unknown')
path_value = payload.get('path', '')
runtime_target = payload.get('runtime_target', '')
target_route = payload.get('target_route', '')
target_method = payload.get('target_method', '')
method = payload.get('method', '') or target_method
report_path = payload.get('suggested_report_path') or f"memory/scans/whitebox-followup-{family}-{Path(payload.get('source_path','unknown')).stem}.md"
abs_report = ws / report_path
abs_report.parent.mkdir(parents=True, exist_ok=True)


def all_task_ids(prefix: str) -> set[str]:
    out = set()
    for path in bus.rglob(f'{prefix}*.json'):
        out.add(path.stem)
    return out


def next_task_id(agent: str) -> str:
    used = all_task_ids(f't-{dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d")}-{agent}-')
    base = dt.datetime.now(dt.timezone.utc).strftime(f't-%Y%m%d-{agent}-')
    idx = 1
    while True:
        tid = f'{base}{idx:03d}'
        if tid not in used:
            return tid
        idx += 1


def resolve_url() -> str:
    if isinstance(path_value, str) and path_value.startswith(('http://', 'https://')):
        return path_value
    route = target_route or ''
    if not route and isinstance(path_value, str) and path_value.startswith('/'):
        route = path_value
    if runtime_target and route:
        return runtime_target.rstrip('/') + route
    return ''


def update_queue(status: str, **extra):
    if not queue_file.exists():
        return
    queue = json.loads(queue_file.read_text(encoding='utf-8'))
    for item in queue.get('items', []):
        if item.get('task_id') == task_id:
            item['status'] = status
            for key, value in extra.items():
                item[key] = value
            break
    queue['generated_at'] = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
    queue_file.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

url = resolve_url()
checks_completed = []
verification_result = {}
conclusion = ''
recommendation = ''
status = 'completed'

if url and visual.exists():
    check = 'access_control' if family in {'authentication_bypass', 'authorization_bypass', 'idor'} else 'general'
    tmp = ws / 'memory' / 'runtime' / f'whitebox-verify-{task_id}.json'
    args = ['node', str(visual), '--url', url, '--check', check, '--output', str(tmp)]
    if family in {'authentication_bypass', 'authorization_bypass', 'idor'}:
        args.append('--expect-deny')
    proc = subprocess.run(args, text=True, capture_output=True)
    if proc.returncode == 0 and tmp.exists():
        data = json.loads(tmp.read_text(encoding='utf-8'))
        res = (data.get('results') or [{}])[0]
        route_verified = bool(res.get('verified') and not res.get('false_positive'))
        verification_result = {
            'risk_level': 'high' if route_verified else 'none',
            'route_resolved': True,
            'dynamic_checked': True,
            'url': url,
            'check': check,
            'verified': res.get('verified', False),
            'false_positive': res.get('false_positive', False),
            'details': res.get('details', ''),
            'screenshot': res.get('screenshot', ''),
            'confidence': res.get('confidence', 0),
        }
        checks_completed.append(f'浏览器动态验证: {check}')
        checks_completed.append('白盒卡与真实页面行为进行关联确认')
        conclusion = '动态验证命中可疑行为，建议进入 report gate。' if route_verified else '已完成动态验证，但未证明可利用行为，暂不进入最终报告。'
        recommendation = '结合 exploit proof 与截图进入 report gate' if route_verified else '继续补充路由、身份态或更强 PoC 后再验证'
        update_queue('completed', completed_at=dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'), report_path=report_path, result_risk_level=verification_result.get('risk_level', 'unknown'), resolved_url=url)
    else:
        verification_result = {
            'risk_level': 'unknown',
            'route_resolved': True,
            'dynamic_checked': False,
            'url': url,
            'details': 'visual-verify 执行失败',
            'stderr': proc.stderr[-500:],
            'stdout': proc.stdout[-500:],
        }
        checks_completed.append('尝试执行浏览器动态验证，但执行失败')
        conclusion = '已识别到可达 URL，但本次动态验证执行失败。'
        recommendation = '检查 Chromium/认证态/目标 URL 后重试'
        update_queue('completed', completed_at=dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'), report_path=report_path, result_risk_level='unknown', resolved_url=url)
else:
    status = 'pending_recon'
    recon_task_id = next_task_id('recon')
    route_payload = {
        'task': 'resolve-whitebox-route',
        'source': 'validate-whitebox-card',
        'origin_task_id': task_id,
        'family': family,
        'ranking_score': payload.get('ranking_score', 0.0),
        'severity': payload.get('severity', 'unknown'),
        'path': path_value,
        'method': method,
        'source_path': payload.get('source_path', ''),
        'sink_path': payload.get('sink_path', ''),
        'runtime_target': runtime_target,
        'target_route': target_route,
        'target_method': target_method,
        'required_auth_state': payload.get('required_auth_state', 'unknown'),
        'exploit_hypothesis': payload.get('exploit_hypothesis', ''),
        'report_rule': payload.get('report_rule', ''),
        'evidence_files': payload.get('evidence_files', []),
        'followup_goal': '解析可达 route/url，成功后回流 exploit 二次验证',
        'suggested_report_path': report_path,
    }
    route_msg = {
        'task_id': recon_task_id,
        'msg_type': 'task',
        'from': 'exploit',
        'to': 'recon',
        'issued_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        'priority': 'high',
        'classification': 'INTERNAL',
        'deadline': '',
        'status': 'queued',
        'payload': route_payload,
    }
    for target in [recon_inbox / f'{recon_task_id}.json', recon_outbox / f'{recon_task_id}.json']:
        target.write_text(json.dumps(route_msg, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    verification_result = {
        'risk_level': 'unknown',
        'route_resolved': False,
        'dynamic_checked': False,
        'url': '',
        'details': '当前白盒卡未能解析为可直接访问的 URL，已自动派生 recon 路由解析任务。',
        'recon_task_id': recon_task_id,
    }
    checks_completed.append('检查白盒卡 source/sink 证据')
    checks_completed.append('确认当前卡片缺少可直接访问的 route/url')
    checks_completed.append(f'自动派生 recon 路由解析任务: {recon_task_id}')
    conclusion = '当前未解析出可直接验证的路由，已自动派生给 recon 做路由解析。'
    recommendation = '等待 recon 解析结果回流后，自动触发 exploit 二次验证'
    update_queue('pending_recon', recon_task_id=recon_task_id, route_resolution_status='queued', report_path=report_path, resolved_url='')

report_lines = [
    f'# Whitebox Followup Report - {task_id}',
    '',
    f'- Family: `{family}`',
    f'- Severity: `{payload.get("severity", "unknown")}`',
    f'- Ranking Score: `{payload.get("ranking_score", 0.0)}`',
    f'- Source Path: `{payload.get("source_path", "")}`',
    f'- Sink Path: `{payload.get("sink_path", "")}`',
    f'- Runtime Target: `{runtime_target}`',
    f'- Resolved URL: `{url}`',
    '',
    '## Whitebox Evidence',
    '',
    f'- Hypothesis: {payload.get("exploit_hypothesis", "")}',
    f'- Report Rule: {payload.get("report_rule", "")}',
    f'- Fix Patterns: {", ".join(payload.get("fix_patterns", []))}',
    f'- Verification Scripts: {", ".join(payload.get("verification_scripts", []))}',
    '',
    '## Verification Result',
    '',
    f'- Route Resolved: `{verification_result.get("route_resolved", False)}`',
    f'- Dynamic Checked: `{verification_result.get("dynamic_checked", False)}`',
    f'- Risk Level: `{verification_result.get("risk_level", "unknown")}`',
    f'- Details: {verification_result.get("details", "")}',
    '',
    '## Checks Completed',
    '',
]
for step in checks_completed:
    report_lines.append(f'- {step}')
report_lines.extend(['', '## Conclusion', '', f'- {conclusion}', f'- Recommendation: {recommendation}', ''])
abs_report.write_text('\n'.join(report_lines), encoding='utf-8')

receipt = {
    'task_id': task_id,
    'from': 'exploit',
    'to': 'main',
    'timestamp': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'task_type': 'validate-whitebox-card',
    'status': status,
    'family': family,
    'target': runtime_target,
    'endpoint': path_value,
    'resolved_url': url,
    'source': 'whitebox-followup-queue',
    'verification_result': verification_result,
    'checks_completed': checks_completed,
    'conclusion': conclusion,
    'recommendation': recommendation,
    'report_path': report_path,
}
(outbox / f'{task_id}.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
msg['status'] = 'done'
msg_path.write_text(json.dumps(msg, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(receipt, ensure_ascii=False, indent=2))
PY
