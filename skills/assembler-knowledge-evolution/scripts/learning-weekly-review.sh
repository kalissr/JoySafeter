#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="/root/.openclaw/workspace/memory/learning"
REVIEW_DIR="$BASE_DIR/reviews"
REPAIR_DIR="$BASE_DIR/repair-cases"
YEAR_TAG="$(date '+%Y')"
WEEK_TAG="$(date '+%V')"
OUTFILE="$REVIEW_DIR/${YEAR_TAG}-week-${WEEK_TAG}.md"

mkdir -p "$REVIEW_DIR" "$REPAIR_DIR"

python3 - "$BASE_DIR" "$OUTFILE" "$YEAR_TAG" "$WEEK_TAG" "$REPAIR_DIR" <<'PY2'
from pathlib import Path
import re
import sys
from datetime import date

base_dir = Path(sys.argv[1])
outfile = Path(sys.argv[2])
year_tag = sys.argv[3]
week_tag = sys.argv[4]
repair_dir = Path(sys.argv[5])

def parse_day(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    blocks = re.findall(r'## 条目 \d+\n(.*?)(?=\n## 条目 \d+\n|\n## 高价值条目二次精炼\n|\n## 值得提升到 skills/ 的候选\n|\n## 今日结论\n|\Z)', text, flags=re.S)
    items = []
    for block in blocks:
        item = {'date': path.stem, 'title': '', 'source': '', 'category': '', 'link': '', 'summary': '', 'cred': '', 'repro': '', 'memory': '', 'skills': ''}
        for line in block.splitlines():
            s = line.strip()
            if s.startswith('- 标题:'):
                item['title'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 来源平台:'):
                item['source'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 主题分类:'):
                item['category'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 链接:'):
                item['link'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 核心思路:'):
                item['summary'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 可信度等级:'):
                item['cred'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 是否值得复现:'):
                item['repro'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 是否值得写入长期记忆:'):
                item['memory'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 是否值得提升到 skills/:'):
                item['skills'] = s.split(':', 1)[1].strip()
        if item['title']:
            items.append(item)
    return items

def parse_repair(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    blocks = re.findall(r'### (.+?) \| (.+?)\n(.*?)(?=\n### |\Z)', text, flags=re.S)
    cases = []
    for timestamp, task, block in blocks:
        item = {'date': path.stem, 'task': task.strip(), 'anomaly': '', 'verify': '', 'root': ''}
        for line in block.splitlines():
            s = line.strip()
            if s.startswith('- 异常类型:'):
                item['anomaly'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 验证结果:'):
                item['verify'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 根因:'):
                item['root'] = s.split(':', 1)[1].strip()
        cases.append(item)
    return cases

week_items = []
for path in sorted(base_dir.glob('????-??-??.md')):
    y, w, _ = date.fromisoformat(path.stem).isocalendar()
    if str(y) == year_tag and f'{w:02d}' == week_tag:
        week_items.extend(parse_day(path))

repair_items = []
for path in sorted(repair_dir.glob('????-??-??.md')):
    y, w, _ = date.fromisoformat(path.stem).isocalendar()
    if str(y) == year_tag and f'{w:02d}' == week_tag:
        repair_items.extend(parse_repair(path))

if not week_items and not repair_items:
    outfile.write_text(f'# 每周学习复盘 {year_tag}-W{week_tag}\n\n- 本周暂无学习摘要或自治修复案例。\n', encoding='utf-8')
    print(f'[INFO] 本周暂无学习摘要，已生成占位复盘: {outfile}')
    raise SystemExit(0)

def unique_by(items, key):
    seen = set()
    out = []
    for item in items:
        marker = item.get(key) or item.get('title') or item.get('task')
        if not marker or marker in seen:
            continue
        seen.add(marker)
        out.append(item)
    return out

unique_items = unique_by(week_items, 'link')
high_items = [i for i in unique_items if i['cred'] == '高']
repro_items = [i for i in unique_items if i['repro'] == '是']
memory_items = [i for i in unique_items if i['memory'] == '是']
skills_items = [i for i in unique_items if i['skills'] == '是']
category_counts = {}
for item in unique_items:
    category_counts[item['category']] = category_counts.get(item['category'], 0) + 1
next_focus = [name for name, _ in sorted(category_counts.items(), key=lambda kv: kv[1], reverse=True)[:3] if name]
lines = [
    f'# 每周学习复盘 {year_tag}-W{week_tag}',
    '',
    '## 本周学习概况',
    '',
    f'- 学习条目总数: {len(unique_items)}',
    f'- 高可信度条目数: {len(high_items)}',
    f'- 值得复现条目数: {len(repro_items)}',
    f'- 值得写入长期记忆条目数: {len(memory_items)}',
    f'- 值得提升到 skills/ 的条目数: {len(skills_items)}',
    f'- 自治修复案例数: {len(repair_items)}',
    '',
    '## 值得写入长期记忆的内容',
    '',
]
for item in memory_items:
    lines.append(f'- {item["title"]} | {item["source"]} | {item["date"]}')
if not memory_items:
    lines.append('- 本周暂无长期记忆条目')
lines.extend(['', '## 值得提升到 skills/ 的内容', ''])
for item in skills_items:
    lines.append(f'- {item["title"]} | {item["source"]} | {item["date"]}')
if not skills_items:
    lines.append('- 本周暂无 skills/ 候选')
lines.extend(['', '## 自治修复案例', ''])
for item in repair_items:
    lines.append(f'- {item["task"]} | {item["anomaly"]} | 验证: {item["verify"]} | {item["date"]}')
if not repair_items:
    lines.append('- 本周暂无自治修复案例')
lines.extend(['', '## 下周重点学习方向', ''])
for item in next_focus:
    lines.append(f'- {item}')
if not next_focus:
    lines.append('- 继续补充高质量学习输入')
outfile.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(f'[OK] 已生成每周学习复盘文件: {outfile}')
PY2
