#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
OUTDIR="$WS/skills/generated"
INDEX_FILE="$OUTDIR/INDEX.md"
mkdir -p "$OUTDIR"

python3 - "$WS" "$OUTDIR" "$INDEX_FILE" <<'PY'
from pathlib import Path
import re
import sys

ws = Path(sys.argv[1])
outdir = Path(sys.argv[2])
index_file = Path(sys.argv[3])
learning_dir = ws / 'memory/learning'
longterm = learning_dir / 'LONGTERM_INDEX.md'

def slugify(text):
    text = text.lower()
    text = re.sub(r'[^a-z0-9\u4e00-\u9fff]+', '-', text)
    return text.strip('-') or 'skill-draft'

def collect_candidates():
    items = []
    for path in sorted(learning_dir.glob('????-??-??.md')):
        text = path.read_text(encoding='utf-8', errors='ignore')
        blocks = re.findall(r'### 候选 \d+: (.+?)\n- 候选理由: (.+?)\n- 建议沉淀方向: (.+?)\n', text, flags=re.S)
        for title, reason, direction in blocks:
            items.append({'date': path.stem, 'title': title.strip(), 'reason': reason.strip(), 'direction': direction.strip()})
    if longterm.exists():
        text = longterm.read_text(encoding='utf-8', errors='ignore')
        title = None
        worth = ''
        for line in text.splitlines():
            if line.startswith('### '):
                title = line[4:].strip()
                worth = ''
            elif line.startswith('- 建议提升到 skills/:'):
                worth = line.split(':', 1)[1].strip()
                if title and '是' in worth:
                    items.append({'date': 'longterm', 'title': title, 'reason': '已进入长期学习索引', 'direction': '整理为可执行技能草稿'})
    return items

def normalize_direction(direction):
    for token in ['`', '。', '可沉淀为', '或']:
        direction = direction.replace(token, ' ')
    direction = re.sub(r'\s+', ' ', direction).strip()
    return direction

items = collect_candidates()
groups = {}
for item in items:
    key = normalize_direction(item['direction']) or item['title']
    groups.setdefault(key, []).append(item)

index_lines = ['# 技能草稿索引', '', '> 由 `scripts/promote-skill-candidates.sh` 自动生成。', '']
for direction, entries in sorted(groups.items(), key=lambda kv: len(kv[1]), reverse=True):
    top_titles = []
    seen = set()
    for entry in entries:
        if entry['title'] not in seen:
            seen.add(entry['title'])
            top_titles.append(entry['title'])
    slug = slugify(direction)[:80]
    draft_path = outdir / f'{slug}.md'
    lines = [
        f'# 技能草稿: {direction}',
        '',
        '## 为什么值得沉淀',
        '',
        f'- 候选条目数: {len(entries)}',
        '- 目标: 把学习候选转成可复用的检查清单、复现模板或操作流程。',
        '',
        '## 来源条目',
        '',
    ]
    for entry in top_titles[:10]:
        lines.append(f'- {entry}')
    lines.extend([
        '',
        '## 初版结构',
        '',
        '- 适用场景: 待补充',
        '- 前置条件: 待补充',
        '- 最小验证步骤: 待补充',
        '- 常见误区: 待补充',
        '- 产出模板: 待补充',
        '',
        '## 待补充证据',
        '',
    ])
    for item in entries[:10]:
        lines.append(f"- [{item['date']}] {item['title']} | {item['reason']}")
    draft_path.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    index_lines.append(f'- `{draft_path.relative_to(ws)}` | 候选 {len(entries)} 条 | 主题: {direction}')
index_file.write_text('\n'.join(index_lines) + '\n', encoding='utf-8')
print(f'[OK] 生成技能草稿 {len(groups)} 份')
PY
