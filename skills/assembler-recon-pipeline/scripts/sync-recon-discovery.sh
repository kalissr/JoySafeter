#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
PROMOTED_DIR="$WS/skills/promoted"
GENERATED_DIR="$WS/skills/generated"
ASSET_RECON="$WS/skills/asset-recon.md"
VULN_METHOD="$WS/skills/vuln-hunting-methodology.md"
STATE_FILE="$WS/memory/runtime/recon-capability-state.md"
AUTO_FILE="$GENERATED_DIR/recon-discovery-autoupdate.md"
CAP_REGISTRY="$WS/memory/runtime/capability-registry.json"

mkdir -p "$GENERATED_DIR" "$(dirname "$STATE_FILE")"

python3 - "$PROMOTED_DIR" "$AUTO_FILE" "$ASSET_RECON" "$VULN_METHOD" "$STATE_FILE" "$CAP_REGISTRY" <<'PY'
from pathlib import Path
import re
import sys
from datetime import datetime, timezone

promoted_dir = Path(sys.argv[1])
auto_file = Path(sys.argv[2])
asset_recon = Path(sys.argv[3])
vuln_method = Path(sys.argv[4])
state_file = Path(sys.argv[5])
cap_registry = Path(sys.argv[6])

section_order = ['适用场景', '触发信号', '核心检查清单', '最小验证步骤', '常见误区', '产出模板']
meta_title_markers = {'技能草稿', '条目精炼', 'recon-discovery-autoupdate'}
recon_markers = {
    'xss','csrf','sql','sqli','ssrf','rce','idor','jwt','oauth','saml','auth','login',
    'upload','graphql','api','redirect','callback','passport','cas','file','image','avatar',
    '上传','认证','登录','回调','重定向','令牌','文件','图片','富文本','参数'
}
# 工具型技能标记词：命中即视为侦察相关工具能力
tool_markers = {
    'scrapling','subfinder','httpx','nuclei','afrog','nmap','ffuf','feroxbuster',
    'linkfinder','waybackurls','gau','hakrawler','katana','gospider','crawl',
    '爬取','抓取','深挖','网页深挖','动态渲染','反爬','指纹识别','存活探测',
    'asset-web-scrape','recon-pipeline','asset-stack','asset-corp',
    'web scraping','fingerprint','discovery','enumeration'
}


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


def is_recon_relevant(title: str, sections: dict, raw_text: str):
    if any(marker in title for marker in meta_title_markers):
        return False
    corpus = (' '.join([title] + sum(sections.values(), [])) + ' ' + raw_text).lower()
    return (
        any(marker in corpus for marker in recon_markers) or
        any(marker in corpus for marker in tool_markers)
    )


def top_items(items, n):
    out = []
    for item in items:
        clean = re.sub(r'^(?:-\s+|\d+\.\s+)', '', item).strip()
        if clean and clean not in out:
            out.append(clean)
        if len(out) >= n:
            break
    return out

registry_map = {}
if cap_registry.exists():
    try:
        reg = __import__('json').loads(cap_registry.read_text(encoding='utf-8'))
        for item in reg.get('capabilities', []):
            registry_map[Path(item.get('source_path', '')).name] = item
    except Exception:
        registry_map = {}

profiles = []
for path in sorted(promoted_dir.glob('*.md')):
    if path.name == 'INDEX.md':
        continue
    title, sections, raw = parse_sections(path)
    reg_item = registry_map.get(path.name)
    if reg_item:
        if not (reg_item.get('recon_relevant') or 'asset_recon' in reg_item.get('sync_targets', [])):
            continue
    elif not is_recon_relevant(title, sections, raw):
        continue
    profiles.append({
        'title': title,
        'path': path,
        'scene': top_items(sections['适用场景'], 1),
        'signals': top_items(sections['触发信号'], 4),
        'checks': top_items(sections['核心检查清单'], 4),
        'steps': top_items(sections['最小验证步骤'], 3),
        'pitfalls': top_items(sections['常见误区'], 2),
    })

lines = [
    '# 侦察发现自动补充规则',
    '',
    '> 由 `scripts/sync-recon-discovery.sh` 自动生成。每当 `skills/promoted/` 发生变化时，此文件会刷新。',
    '',
    '## 当前已吸收的正式技能',
    '',
]
for profile in profiles:
    lines.append(f'- {profile["title"]}')
lines.extend(['', '## 自动补充到侦察发现的内容', ''])
for profile in profiles:
    lines.append(f'### {profile["title"]}')
    if profile['scene']:
        lines.append('- 适用场景:')
        for item in profile['scene']:
            lines.append(f'  - {item}')
    if profile['signals']:
        lines.append('- 触发信号:')
        for item in profile['signals']:
            lines.append(f'  - {item}')
    if profile['checks']:
        lines.append('- 侦察补充检查:')
        for item in profile['checks']:
            lines.append(f'  - {item}')
    if profile['steps']:
        lines.append('- 后续验证方向:')
        for item in profile['steps']:
            lines.append(f'  - {item}')
    lines.append('')
auto_file.write_text('\n'.join(lines).rstrip() + '\n', encoding='utf-8')

asset_dynamic = ['## 自动补充的侦察发现规则', '']
for profile in profiles:
    asset_dynamic.append(f'### 来自: {profile["title"]}')
    for item in profile['signals']:
        asset_dynamic.append(f'- 触发信号: {item}')
    for item in profile['checks']:
        asset_dynamic.append(f'- 补充检查: {item}')
    asset_dynamic.append('')
asset_dynamic.append('- 以上条目由 `skills/promoted/` 自动同步，不再依赖人工逐条维护。')
asset_dynamic_text = '\n'.join(asset_dynamic).rstrip() + '\n'

vuln_dynamic = ['## 自动补充的攻击面与验证方向', '']
for profile in profiles:
    vuln_dynamic.append(f'### 来自: {profile["title"]}')
    for item in profile['checks']:
        vuln_dynamic.append(f'- 新增检查项: {item}')
    for item in profile['steps']:
        vuln_dynamic.append(f'- 最小验证路径: {item}')
    for item in profile['pitfalls']:
        vuln_dynamic.append(f'- 常见误区: {item}')
    vuln_dynamic.append('')
vuln_dynamic.append('- 以上条目由 `skills/promoted/` 自动同步，用于补足后续漏洞发现与验证方向。')
vuln_dynamic_text = '\n'.join(vuln_dynamic).rstrip() + '\n'


def replace_or_append(path: Path, start_marker: str, end_marker: str, replacement: str):
    text = path.read_text(encoding='utf-8', errors='ignore')
    block = f'{start_marker}\n{replacement}{end_marker}'
    pattern = re.compile(re.escape(start_marker) + r'.*?' + re.escape(end_marker), re.S)
    if pattern.search(text):
        text = pattern.sub(block, text)
    else:
        text = text.rstrip() + '\n\n' + block + '\n'
    path.write_text(text, encoding='utf-8')

replace_or_append(asset_recon, '<!-- AUTO_RECON_DISCOVERY_START -->', '<!-- AUTO_RECON_DISCOVERY_END -->', asset_dynamic_text)
replace_or_append(vuln_method, '<!-- AUTO_VULN_DISCOVERY_START -->', '<!-- AUTO_VULN_DISCOVERY_END -->', vuln_dynamic_text)

now = datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')
state = [
    '# 侦察能力自动同步状态',
    '',
    f'- 更新时间: {now}',
    f'- 已吸收正式技能数: {len(profiles)}',
    f'- 自动补充规则文件: `{auto_file}`',
    f'- 已回写: `{asset_recon.name}`, `{vuln_method.name}`',
    '',
    '## 已吸收技能',
    '',
]
for profile in profiles:
    state.append(f'- {profile["title"]}')
state_file.write_text('\n'.join(state).rstrip() + '\n', encoding='utf-8')

print(f'[OK] 已生成: {auto_file}')
print(f'[OK] 已回写: {asset_recon.name}, {vuln_method.name}')
print(f'[OK] 已记录状态: {state_file}')
PY
