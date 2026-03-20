#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

STATE="$WS/memory/runtime/closed-loop-state.json"
REPORT_STATE="$WS/memory/runtime/report-delivery-state.json"
TODAY="$(date -u +%Y-%m-%d)"

python3 - "$WS" "$STATE" "$REPORT_STATE" "$TODAY" <<'PY2'
from pathlib import Path
import datetime as dt
import json
import re
import sys

ws = Path(sys.argv[1])
state_path = Path(sys.argv[2])
report_state_path = Path(sys.argv[3])
today = sys.argv[4]


def load_json(path, default):
    if not path.exists():
        return default
    try:
        return json.loads(path.read_text(encoding='utf-8'))
    except Exception:
        return default


def parse_utc(value):
    if not value:
        return None
    for fmt in ('%Y-%m-%d %H:%M:%S UTC', '%Y-%m-%dT%H:%M:%S.%fZ', '%Y-%m-%dT%H:%M:%SZ'):
        try:
            dt_obj = dt.datetime.strptime(value, fmt)
            return dt_obj.replace(tzinfo=dt.timezone.utc)
        except ValueError:
            continue
    return None


def replace_or_append_block(path: Path, start: str, end: str, body: str, prefix: str = ''):
    text = path.read_text(encoding='utf-8', errors='ignore') if path.exists() else prefix
    if text and not text.endswith('\n'):
        text += '\n'
    block = f'{start}\n{body.rstrip()}\n{end}'
    pattern = re.compile(re.escape(start) + r'.*?' + re.escape(end), re.S)
    if start in text and end in text:
        text = pattern.sub(block, text, count=1)
    else:
        if text.strip():
            text = text.rstrip() + '\n\n' + block + '\n'
        else:
            text = (prefix.rstrip() + '\n\n' if prefix else '') + block + '\n'
    path.write_text(text, encoding='utf-8')


scoreboard = load_json(ws / 'memory/runtime/scoreboard.json', {'latest': {}})
meta_eval = load_json(ws / 'memory/evals/meta-eval-latest.json', {'metrics': {}})
release = load_json(ws / 'memory/runtime/release-state.json', {'status': 'unknown'})
change_queue = load_json(ws / 'memory/runtime/change-queue.json', {'items': []})
task_state = load_json(ws / 'memory/runtime/task-state.json', {'tasks': {}})
task_graph = load_json(ws / 'memory/runtime/task-graph.json', {'nodes': []})
core_history = load_json(ws / 'memory/runtime/core-change-history.json', {'items': []})
report_state = load_json(report_state_path, {'generated_at': '', 'deliveries': {'daily_report': {}, 'alerts': {}}})
capability_state = load_json(ws / 'memory/runtime/capability-state.json', {'items': []})
tool_events_path = ws / 'memory/runtime/tool-install-events.jsonl'
cost_state = load_json(ws / 'memory/runtime/cost-state.json', {'current_daily_cost': 0, 'daily_limit': 100, 'cost_pct': 0, 'level': 'normal'})
control_health = load_json(ws / 'memory/runtime/control-plane-health.json', {'status': 'unknown', 'queue': {'stalled': False}, 'blockers': []})

now_dt = dt.datetime.now(dt.timezone.utc)
now = now_dt.strftime('%Y-%m-%d %H:%M:%S UTC')
learning_file = ws / 'memory/learning' / f'{today}.md'
if not learning_file.exists():
    learning_file = ws / 'memory/learning' / f'{(now_dt - dt.timedelta(days=1)).strftime("%Y-%m-%d")}.md'
learning_text = learning_file.read_text(encoding='utf-8', errors='ignore') if learning_file.exists() else ''
learning_count = learning_text.count('## 条目')

daily_path = ws / 'memory' / f'{today}.md'
if not daily_path.exists():
    daily_path.write_text(f'# {today}\n', encoding='utf-8')
daily_text = daily_path.read_text(encoding='utf-8', errors='ignore')
repair_count = len(re.findall(r'^- \[', daily_text, flags=re.M))

queue_items = change_queue.get('items', [])
queued = [item for item in queue_items if item.get('status') == 'queued']
promoted = [item for item in queue_items if item.get('status') == 'promoted']
executed = [item for item in queue_items if item.get('status') == 'executed']
executed_any = [item for item in queue_items if (item.get('result') or {}).get('executed_at')]
health_status = control_health.get('status', 'unknown')
queue_health = control_health.get('queue', {})
health_blockers = list(control_health.get('blockers', []))

failures = []
for task_id, row in task_state.get('tasks', {}).items():
    failures_count = int(row.get('consecutive_failures', 0))
    if failures_count >= 2:
        failures.append({
            'id': task_id,
            'failures': failures_count,
            'status': row.get('status', 'unknown'),
            'last_run_at': row.get('last_run_at', ''),
        })
failures.sort(key=lambda item: (-item['failures'], item['id']))

eligible_nodes = [node for node in task_graph.get('nodes', []) if node.get('status') == 'eligible']
focus_candidates = [node.get('id') for node in eligible_nodes[:3]]
recent_kernel = []
for item in reversed(core_history.get('items', [])):
    if item.get('status') in {'applied', 'promoted'}:
        recent_kernel.append(item.get('title', item.get('change_id', 'unknown')))
    if len(recent_kernel) >= 3:
        break

overall_score = float(scoreboard.get('latest', {}).get('overall_score', 0.0))
meta_score = float(meta_eval.get('metrics', {}).get('overall_score', 0.0))
release_status = release.get('status', 'unknown')

installed_today = []
blocked_installs_today = []
if tool_events_path.exists():
    for raw in tool_events_path.read_text(encoding='utf-8', errors='ignore').splitlines():
        raw = raw.strip()
        if not raw:
            continue
        try:
            item = json.loads(raw)
        except Exception:
            continue
        if not str(item.get('generated_at', '')).startswith(today):
            continue
        if item.get('status') == 'installed':
            installed_today.append(item)
        elif item.get('status') == 'blocked':
            blocked_installs_today.append(item)

seen = set()
installed_today_unique = []
for item in reversed(installed_today):
    key = item.get('tool', '')
    if key in seen:
        continue
    seen.add(key)
    installed_today_unique.append(item)
installed_today_unique.reverse()

seen = set()
blocked_installs_today_unique = []
for item in reversed(blocked_installs_today):
    key = item.get('tool', '')
    if key in seen:
        continue
    seen.add(key)
    blocked_installs_today_unique.append(item)
blocked_installs_today_unique.reverse()

blocked_tools = [item for item in capability_state.get('items', []) if item.get('status') == 'blocked']

if health_status == 'failed':
    primary_focus = '先自修控制面，恢复关键脚本和执行链'
elif queue_health.get('stalled'):
    primary_focus = '先解除队列停滞，恢复排队提案持续推进'
elif failures:
    primary_focus = f"先压失败面，优先修复 {failures[0]['id']}"
elif blocked_installs_today_unique:
    primary_focus = f"先解决工具安装受阻：{blocked_installs_today_unique[0].get('tool', 'unknown')}"
elif release_status != 'ready' or meta_score < 0.78:
    primary_focus = '先稳验证与发布闸门，避免低质量变更晋级'
elif learning_count >= 10 and len(queued) <= 1:
    primary_focus = '把当天学习条目继续转成工程提案和正式技能'
elif queued:
    primary_focus = f"推进排队提案：{queued[0].get('title', 'unknown')}"
elif focus_candidates:
    primary_focus = f"推进当前高优任务：{focus_candidates[0]}"
else:
    primary_focus = '维持自治节奏，继续积累高价值研究输出'

blockers = []
if health_blockers:
    blockers.extend(health_blockers[:3])
if queue_health.get('stalled'):
    blockers.append('排队提案停滞，需要优先恢复执行链')
if failures:
    blockers.append('连续失败任务: ' + ', '.join(item['id'] for item in failures[:3]))
if release_status != 'ready':
    blockers.append(f"发布闸门异常: {release_status}")
if meta_score < 0.70:
    blockers.append(f"meta-eval 偏低: {meta_score}")
if blocked_installs_today_unique:
    blockers.append('工具安装受阻: ' + ', '.join(item.get('tool', 'unknown') for item in blocked_installs_today_unique[:3]))
if blocked_tools and not blocked_installs_today_unique:
    blockers.append('工具可用性受阻: ' + ', '.join(item.get('tool', 'unknown') for item in blocked_tools[:3]))
if not blockers:
    blockers.append('今日无重大阻塞')
blockers = list(dict.fromkeys(blockers))

next_actions = []
if health_status == 'failed':
    next_actions.append('先运行 `control-plane-self-check --auto-restore`，恢复关键脚本语法与执行链')
if queue_health.get('stalled'):
    next_actions.append('优先恢复 `execute-change-queue` 连续推进，避免排队提案长期堆积')
if failures:
    next_actions.append(f"观察并修复连续失败任务 `{failures[0]['id']}`，必要时触发 quarantine / deprioritize")
if blocked_installs_today_unique:
    next_actions.append('处理工具安装失败项，优先排查依赖、源和权限问题')
elif blocked_tools:
    next_actions.append('修复当前 blocked 工具，恢复自治链所需依赖')
if queued:
    next_actions.append(f"推进排队提案 `{queued[0].get('title', 'unknown')}` 进入沙箱和验证")
elif focus_candidates:
    next_actions.append(f"执行高优任务 `{focus_candidates[0]}`，保持目标板持续推进")
if learning_count >= 8 and len(next_actions) < 3:
    next_actions.append('把当天学习条目继续蒸馏为技能草稿、正式技能和执行骨架')
if release_status != 'ready' or meta_score < 0.78:
    next_actions.append('优先跑验证链：validate-system / meta-eval / release-gate')
if len(next_actions) < 3:
    next_actions.append('同步 README / 状态页 / 运行态文件，保持文档与控制面一致')
next_actions = list(dict.fromkeys(next_actions))[:3]

heartbeat_checks = []
if health_status == 'failed':
    heartbeat_checks.append('控制面自检失败时，优先恢复关键脚本，再决定是否继续执行任务')
if queue_health.get('stalled'):
    heartbeat_checks.append('当排队提案停滞时，先恢复 execute-change-queue，再判断系统是否健康')
if failures:
    heartbeat_checks.append(f"先检查 `{failures[0]['id']}` 的失败原因与最近一次修复结果")
if blocked_installs_today_unique:
    heartbeat_checks.append(f"先排查 `{blocked_installs_today_unique[0].get('tool', 'unknown')}` 的安装失败原因")
if focus_candidates:
    heartbeat_checks.append(f"优先关注可执行任务 `{focus_candidates[0]}`")
if learning_count >= 8:
    heartbeat_checks.append('有足够学习条目时，优先推进 knowledge-distill / innovation-proposer')
if meta_score < 0.78 or release_status != 'ready':
    heartbeat_checks.append('验证链优先于扩展链，先稳住 meta-eval 和发布闸门')
heartbeat_checks.append('无新正式技能、无严重异常、无关键资源变化时，保持静默回复 NO_REPLY')
heartbeat_checks = heartbeat_checks[:5]

auto_targets = ['MEMORY.md', 'HEARTBEAT.md', f'memory/{today}.md']
cost_usd = round(float(cost_state.get('current_daily_cost', 0)), 4)
cost_pct = float(cost_state.get('cost_pct', 0))
cost_level = cost_state.get('level', 'normal')
installed_summary = '、'.join(item.get('tool', 'unknown') for item in installed_today_unique[:3]) or '无'
blocked_install_summary = '、'.join(item.get('tool', 'unknown') for item in blocked_installs_today_unique[:3]) or '无'
cost_limit = round(float(cost_state.get('daily_limit', 12000)), 4)
summary_line = f"主焦点={primary_focus} | 已用额度={cost_usd}/{cost_limit}({cost_pct}%/{cost_level}) | 学习={learning_count} | 修复={repair_count} | 排队={len(queued)} | 新装工具={installed_summary} | 安装受阻={blocked_install_summary} | 阻塞={blockers[0]}"

memory_body_lines = [
    '## 自动回顾快照',
    '',
    f'- 最近刷新: {now}',
    f'- 当前主焦点: {primary_focus}',
    f'- 综合分数 / meta-eval: {overall_score} / {meta_score}',
    f'- 发布闸门: {release_status}',
    f'- 今日学习条目 / 自治修复 / 排队提案: {learning_count} / {repair_count} / {len(queued)}',
    f'- 今日新增晋级 / 累计已执行提案: {len(promoted)} / {len(executed_any)}',
    f'- 今日新装工具 / 安装受阻: {len(installed_today_unique)} / {len(blocked_installs_today_unique)}',
    f'- 当前已用额度: {cost_usd} / {cost_limit} ({cost_pct}%) 状态={cost_level}',
    f'- 最近内核动作: {"；".join(recent_kernel) if recent_kernel else "暂无"}',
    '',
    '### 当前阻塞',
]
memory_body_lines.extend(f'- {item}' for item in blockers[:3])
memory_body_lines.extend(['', '### 工具安装动态'])
if installed_today_unique:
    memory_body_lines.extend(f"- 新装: `{item.get('tool', 'unknown')}` | {item.get('version', 'unknown')}" for item in installed_today_unique[:3])
if blocked_installs_today_unique:
    memory_body_lines.extend(f"- 受阻: `{item.get('tool', 'unknown')}` | {item.get('notes', '')[:120]}" for item in blocked_installs_today_unique[:3])
if not installed_today_unique and not blocked_installs_today_unique:
    memory_body_lines.append('- 今日无新装工具，现有能力状态保持稳定')
memory_body_lines.extend(['', '### 自动建议下一步'])
memory_body_lines.extend(f'- {item}' for item in next_actions)
memory_body = '\n'.join(memory_body_lines)

heartbeat_body = '\n'.join([
    '## 自动焦点（闭环写回）',
    '',
    '> 由 `scripts/closed-loop-maintenance.sh` 自动刷新，只覆盖本区块。',
    '',
    f'- 最近刷新: {now}',
    f'- 当前主焦点: {primary_focus}',
    f'- 今日新装工具 / 安装受阻: {len(installed_today_unique)} / {len(blocked_installs_today_unique)}',
    '- 下一轮优先检查:',
    *(f'  - {item}' for item in heartbeat_checks),
    '- 自动写回目标:',
    *(f'  - {item}' for item in auto_targets),
])

note_body = '\n'.join([
    '## 闭环自优化快照',
    '',
    f'- 更新时间: {now}',
    f'- 主焦点: {primary_focus}',
    f'- 综合分数 / meta-eval / 发布闸门: {overall_score} / {meta_score} / {release_status}',
    f'- 模板与记忆写回: {", ".join(auto_targets)}',
    f'- 今日新装工具 / 安装受阻: {len(installed_today_unique)} / {len(blocked_installs_today_unique)}',
    '- 关键阻塞:',
    *(f'  - {item}' for item in blockers[:3]),
    '- 下一步:',
    *(f'  - {item}' for item in next_actions),
])

replace_or_append_block(ws / 'MEMORY.md', '<!-- AUTO_DAILY_CLOSED_LOOP_START -->', '<!-- AUTO_DAILY_CLOSED_LOOP_END -->', memory_body)
replace_or_append_block(ws / 'HEARTBEAT.md', '<!-- AUTO_HEARTBEAT_FOCUS_START -->', '<!-- AUTO_HEARTBEAT_FOCUS_END -->', heartbeat_body)
replace_or_append_block(daily_path, '<!-- AUTO_CLOSED_LOOP_START -->', '<!-- AUTO_CLOSED_LOOP_END -->', note_body, prefix=f'# {today}')

state_payload = {
    'generated_at': now,
    'status': 'ok',
    'primary_focus': primary_focus,
    'overall_score': overall_score,
    'meta_eval_score': meta_score,
    'release_status': release_status,
    'learning_count': learning_count,
    'repair_count': repair_count,
    'queued_count': len(queued),
    'promoted_count': len(promoted),
    'blockers': blockers[:3],
    'next_actions': next_actions,
    'focus_candidates': focus_candidates,
    'recent_kernel_actions': recent_kernel,
    'updated_targets': auto_targets,
    'installed_tools_today': installed_today_unique,
    'blocked_installs_today': blocked_installs_today_unique,
    'summary_line': summary_line,
    'cost_usd': cost_usd,
    'cost_pct': cost_pct,
    'cost_limit': cost_limit,
    'cost_level': cost_level,
    'control_plane_status': health_status,
    'queue_stalled': bool(queue_health.get('stalled', False)),
}
state_path.write_text(json.dumps(state_payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

report_state['generated_at'] = now
closed = report_state.setdefault('closed_loop', {})
closed['last_generated_at'] = now
closed['status'] = state_payload['status']
closed['primary_focus'] = primary_focus
closed['updated_targets'] = auto_targets
closed['blockers'] = blockers[:3]
closed['summary_line'] = summary_line
closed['installed_tools_today'] = installed_today_unique
closed['blocked_installs_today'] = blocked_installs_today_unique
closed['template_write_count'] = 1
closed['memory_write_count'] = 2
report_state_path.write_text(json.dumps(report_state, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

print('# 闭环自优化状态')
print(f'- 时间: {now}')
print(f'- 主焦点: {primary_focus}')
print(f'- 阻塞: {blockers[0]}')
print(f'- 新装工具 / 安装受阻: {len(installed_today_unique)} / {len(blocked_installs_today_unique)}')
print(f'- 写回目标: {", ".join(auto_targets)}')
PY2
