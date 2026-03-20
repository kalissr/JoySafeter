#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="/root/.openclaw/workspace/memory/learning"
INDEX_FILE="$BASE_DIR/LONGTERM_INDEX.md"
REPAIR_DIR="$BASE_DIR/repair-cases"

mkdir -p "$BASE_DIR" "$REPAIR_DIR"

python3 - "$BASE_DIR" "$INDEX_FILE" "$REPAIR_DIR" <<'PY2'
from pathlib import Path
import re
import sys

base_dir = Path(sys.argv[1])
index_file = Path(sys.argv[2])
repair_dir = Path(sys.argv[3])

def parse_learning_file(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    blocks = re.findall(r'## 条目 \d+\n(.*?)(?=\n## 条目 \d+\n|\n## 高价值条目二次精炼\n|\n## 值得提升到 skills/ 的候选\n|\n## 今日结论\n|\Z)', text, flags=re.S)
    items = []
    for block in blocks:
        item = {
            'title': '',
            'link': '',
            'source': '',
            'category': '',
            'summary': '',
            'worth_memory': '',
            'worth_skills': '',
        }
        for line in block.splitlines():
            s = line.strip()
            if s.startswith('- 标题:'):
                item['title'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 链接:'):
                item['link'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 来源平台:'):
                item['source'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 主题分类:'):
                item['category'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 核心思路:'):
                item['summary'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 是否值得写入长期记忆:'):
                item['worth_memory'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 是否值得提升到 skills/:'):
                item['worth_skills'] = s.split(':', 1)[1].strip()
        if '是' in item['worth_memory']:
            item['date'] = path.stem
            items.append(item)
    return items

def parse_repair_cases(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    blocks = re.findall(r'### (.+?) \| (.+?)\n(.*?)(?=\n### |\Z)', text, flags=re.S)
    cases = []
    for timestamp, task, block in blocks:
        item = {'timestamp': timestamp.strip(), 'task': task.strip(), 'anomaly': '', 'root': '', 'repair': '', 'verify': '', 'keywords': ''}
        for line in block.splitlines():
            s = line.strip()
            if s.startswith('- 异常类型:'):
                item['anomaly'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 根因:'):
                item['root'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 修复状态:'):
                item['repair'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 验证结果:'):
                item['verify'] = s.split(':', 1)[1].strip()
            elif s.startswith('- 定向学习关键词:'):
                item['keywords'] = s.split(':', 1)[1].strip()
        item['date'] = path.stem
        cases.append(item)
    return cases

entries = []
for path in sorted(base_dir.glob('????-??-??.md')):
    entries.extend(parse_learning_file(path))

seen = set()
unique_entries = []
for item in sorted(entries, key=lambda x: (x['date'], x['title'])):
    key = item['link'] or item['title']
    if not key or key in seen:
        continue
    seen.add(key)
    unique_entries.append(item)

repair_cases = []
for path in sorted(repair_dir.glob('????-??-??.md')):
    repair_cases.extend(parse_repair_cases(path))

lines = [
    '# 长期学习索引',
    '',
    '这个文件用于汇总值得长期保留的学习条目，方便后续回顾、提炼和提升到 `skills/`。',
    '',
    '## 使用规则',
    '',
    '- 只收录高价值、可复用、值得长期保留的内容',
    '- 每条内容尽量简洁，突出来源、主题和核心价值',
    '- 如果某条内容已经被提升到 `skills/`，可在条目下追加说明',
    '',
    '## 条目索引',
    '',
]

for item in unique_entries:
    lines.append(f"### {item['title'] or '未命名条目'}")
    lines.append(f"- 日期: {item['date']}")
    if item['source']:
        lines.append(f"- 来源平台: {item['source']}")
    if item['category']:
        lines.append(f"- 主题分类: {item['category']}")
    if item['link']:
        lines.append(f"- 链接: {item['link']}")
    if item['summary']:
        lines.append(f"- 核心价值: {item['summary']}")
    if item['worth_skills']:
        lines.append(f"- 建议提升到 skills/: {item['worth_skills']}")
    lines.append('')

lines.extend(['## 自治修复案例', ''])
if repair_cases:
    for case in repair_cases[-20:]:
        lines.append(f"### {case['task']} | {case['date']}")
        lines.append(f"- 异常类型: {case['anomaly']}")
        lines.append(f"- 根因: {case['root']}")
        lines.append(f"- 修复状态: {case['repair']}")
        lines.append(f"- 验证结果: {case['verify']}")
        if case['keywords']:
            lines.append(f"- 定向学习关键词: {case['keywords']}")
        lines.append('')
else:
    lines.append('- 暂无自治修复案例')

index_file.write_text('\n'.join(lines), encoding='utf-8')
print(f'[OK] 已重建长期学习索引: {index_file}')
print(f'[OK] 收录学习条目数: {len(unique_entries)} | 自治修复案例数: {len(repair_cases)}')
PY2
