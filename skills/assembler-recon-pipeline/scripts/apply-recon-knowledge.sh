#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
PROMOTED_DIR="$WS/skills/promoted"
OUTDIR=""
TARGET=""
MODE="web"
PROBE_FILE=""

usage() {
  cat <<USAGE
apply-recon-knowledge.sh — 将 promoted skills 自动反哺到侦察结果

用法:
  apply-recon-knowledge.sh -o <输出目录> [-t <目标>] [-m <模式>] [--probe-file <文件>]
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -t|--target) TARGET="$2"; shift 2 ;;
    -m|--mode) MODE="$2"; shift 2 ;;
    --probe-file) PROBE_FILE="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

if [ -z "$OUTDIR" ]; then
  echo "[ERROR] 必须指定输出目录 (-o)"
  exit 1
fi

mkdir -p "$OUTDIR"
if [ -z "$PROBE_FILE" ]; then
  PROBE_FILE=$(ls -1t "$OUTDIR"/probe_*.txt "$OUTDIR"/httpx_*.txt 2>/dev/null | head -1 || true)
fi

OUTFILE="$OUTDIR/recon-knowledge-brief.md"

python3 - "$PROMOTED_DIR" "$OUTFILE" "$TARGET" "$MODE" "$PROBE_FILE" <<'PY'
from pathlib import Path
import re
import sys

promoted_dir = Path(sys.argv[1])
outfile = Path(sys.argv[2])
target = sys.argv[3]
mode = sys.argv[4]
probe_file = Path(sys.argv[5]) if len(sys.argv) > 5 and sys.argv[5] else None

section_order = ['适用场景', '触发信号', '核心检查清单', '最小验证步骤', '常见误区', '产出模板']
stopwords = {'当','目标','存在','相关','需要','使用','进行','可','以及','并且','如果','是否','所有','入口','场景','流程','检查','验证','模板','排查','清单','最小','路径','影响','范围','建议'}
meta_title_markers = {'技能草稿', '条目精炼', 'recon-discovery-autoupdate'}
alias_rules = [
    (('xss',), {'query','search','redirect','error','callback','page','html','script'}),
    (('oauth','saml','jwt','认证','登录','auth'), {'login','signin','auth','oauth','sso','jwt','passport','cas','callback'}),
    (('upload','上传','文件'), {'upload','file','image','avatar','attachment','media','import','export','cdn'}),
]

corpus = (target or '')
if probe_file and probe_file.exists():
    corpus += '\n' + probe_file.read_text(encoding='utf-8', errors='ignore')
corpus = corpus.lower()


def parse_sections(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    title = path.stem
    m = re.search(r'^#\s+(.+)$', text, re.M)
    if m:
        title = m.group(1).strip()
    sections = {k: [] for k in section_order}
    current = None
    for raw in text.splitlines():
        line = raw.rstrip()
        if line.startswith('## '):
            current = line[3:].strip()
            if current not in sections:
                current = None
            continue
        if not current:
            continue
        s = line.strip()
        if not s:
            continue
        if re.match(r'^-\s+', s) or re.match(r'^\d+\.\s+', s):
            sections[current].append(s)
    return title, sections, text


def extract_keywords(title: str, sections: dict, raw: str):
    tokens = set()
    text = ' '.join([title] + sum(sections.values(), []) + [raw]).lower()
    for t in re.findall(r'[a-z0-9_+-]{3,}', text):
        if t not in stopwords:
            tokens.add(t)
    for t in re.findall(r'[\u4e00-\u9fff]{2,8}', text):
        if t not in stopwords:
            tokens.add(t)
    for seeds, aliases in alias_rules:
        if any(seed in text for seed in seeds):
            tokens.update(aliases)
    return sorted(tokens)

profiles = []
for path in sorted(promoted_dir.glob('*.md')):
    if path.name == 'INDEX.md':
        continue
    title, sections, raw = parse_sections(path)
    if any(marker in title for marker in meta_title_markers):
        continue
    keywords = extract_keywords(title, sections, raw)
    matched = [kw for kw in keywords if kw and kw in corpus]
    score = len(set(matched))
    if score == 0:
        continue
    profiles.append({
        'title': title,
        'path': path,
        'score': score,
        'matched': sorted(set(matched))[:8],
        'sections': sections,
    })

profiles.sort(key=lambda x: (-x['score'], x['title']))
selected = profiles[:5]

if not selected:
    outfile.write_text('# 侦察知识反哺简报\n\n- 当前没有匹配到可自动反哺的正式技能。\n', encoding='utf-8')
    print('[OK] 未命中 promoted skills，已生成空简报')
    raise SystemExit

lines = [
    '# 侦察知识反哺简报',
    '',
    f'- 目标: `{target or "未指定"}`',
    f'- 模式: `{mode}`',
    f'- 探测文件: `{probe_file}`' if probe_file and probe_file.exists() else '- 探测文件: 未找到',
    '',
    '## 命中的正式技能',
    '',
]
for item in selected:
    lines.append(f'- `{item["path"].name}`: 命中关键词 {", ".join(item["matched"])}')
for item in selected:
    lines.extend(['', f'## 技能反哺: {item["title"]}', ''])
    for sec in section_order:
        entries = item['sections'].get(sec) or []
        if not entries:
            continue
        lines.append(f'### {sec}')
        lines.extend(entries)
        lines.append('')
lines.extend([
    '## 接入建议',
    '',
    '- 先按原有侦察流程完成子域、存活、指纹和基础扫描。',
    '- 再根据本简报命中的正式技能，做二次验证和人工复核。',
    '- 将新增发现补充回 `memory/recon/` 或 `memory/scans/` 报告中，形成学习 -> 侦察 -> 记忆的闭环。',
])
outfile.write_text('\n'.join(lines).rstrip() + '\n', encoding='utf-8')
print(f'[OK] 已生成侦察知识反哺简报: {outfile} | 命中技能 {len(selected)} 项')
PY

echo "$OUTFILE"
