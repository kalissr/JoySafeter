#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
DRAFT_DIR="$WS/skills/generated"
OUTDIR="$WS/skills/promoted"
INDEX_FILE="$OUTDIR/INDEX.md"
LEARNING_DIR="$WS/memory/learning"
mkdir -p "$OUTDIR"

python3 - "$DRAFT_DIR" "$OUTDIR" "$INDEX_FILE" "$LEARNING_DIR" <<'PY2'
from pathlib import Path
import re
import sys
import urllib.request
import time

UA = {"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36"}


def fetch_fulltext_jina(url, max_chars=3000):
    try:
        jina_url = 'https://r.jina.ai/' + url
        headers = {**UA, 'Accept': 'text/markdown'}
        req = urllib.request.Request(jina_url, headers=headers)
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode('utf-8', 'ignore')
        lines = raw.splitlines()

        content_start = 0
        for i, ln in enumerate(lines):
            s = ln.strip().lower()
            if any(s.startswith(m) for m in ['tldr', '## introduction', '## overview', '## abstract',
                                              'this post shows', 'this article', 'in this post', 'in this article']):
                content_start = i
                break
        if content_start == 0:
            for i, ln in enumerate(lines):
                s = ln.strip()
                if len(s) > 100 and not re.search(r'portswigger|burp suite|!\[image|^\[|^\*\s*\[', s, re.I):
                    content_start = i
                    break

        nav_noise = re.compile(
            r'portswigger\.net/(users|customers|about|blog|support|solutions|downloads|content|kb)|'
            r'Burp Suite|burpsuite|Download.*Burp|enterprise-enabled|vulnerability scanner|'
            r'share\?url=|twitter\.com/share|whatsapp\.com|reddit\.com/submit|linkedin\.com/sharing|'
            r'View all solutions|Product comparison|Support Center|Get help and advice|'
            r'subscribe|newsletter|cookie|privacy policy', re.I)

        useful = []
        for ln in lines[content_start:]:
            s = ln.strip()
            if not s or len(s) < 8:
                continue
            if s.startswith('Title:') or s.startswith('URL Source:') or s.startswith('Markdown Content:'):
                continue
            if nav_noise.search(s) and len(s) < 200:
                continue
            if re.match(r'^\s*!\[Image \d', s):
                continue
            if re.match(r'^\s*-\s*\[x\]', s):
                continue
            cleaned = re.sub(r'!\[[^\]]*\]\([^)]+\)', '', s)
            cleaned = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', cleaned).strip()
            if cleaned and len(cleaned) > 5:
                useful.append(cleaned)

        return '\n'.join(useful)[:max_chars]
    except Exception as e:
        print(f'[WARN] jina fetch failed: {e}')
        return ''


def parse_draft(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    title = ''
    sources = []
    evidence = []
    section = ''
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith('# 技能草稿:'):
            title = line.split(':', 1)[1].strip()
        elif line.startswith('## '):
            section = line[3:].strip()
        elif section == '来源条目' and line.startswith('- '):
            sources.append(line[2:].strip())
        elif section == '待补充证据' and line.startswith('- '):
            evidence.append(line[2:].strip())
    return {'title': title or path.stem, 'sources': sources, 'evidence': evidence}


def find_source_link(title, learning_dir):
    """Search learning summaries for the link matching a source title."""
    for f in sorted(learning_dir.glob('????-??-??.md'), reverse=True):
        content = f.read_text(encoding='utf-8', errors='ignore')
        idx = content.find(title)
        if idx == -1:
            continue
        chunk = content[max(0, idx-200):idx+500]
        link_match = re.search(r'- 链接:\s*(https?://\S+)', chunk)
        if link_match:
            return link_match.group(1)
    return ''


def extract_skill_from_fulltext(title, fulltext, vuln_type):
    """Extract structured skill content from full article text using broad security-aware patterns."""
    t_lower = (title + ' ' + fulltext).lower()

    scene = ''
    signals = []
    checks = []
    steps = []
    pitfalls = []
    output_template = []

    if 'xss' in t_lower:
        scene = '当发现反射型、存储型、DOM 型 XSS，或需要判断输入上下文和可利用链时使用。'
    elif '文件上传' in title or 'upload' in t_lower or 'file upload' in t_lower:
        scene = '当目标存在文件上传、头像上传、附件上传等入口时使用。'
    elif '认证' in title or 'saml' in t_lower or 'oauth' in t_lower or 'auth' in t_lower:
        scene = '当目标涉及登录、单点登录、第三方授权、令牌校验或签名校验时使用。'
    elif 'rce' in t_lower or 'remote code' in t_lower:
        scene = '当目标存在可能触发远程代码执行的入口时使用。'
    elif 'sql' in t_lower and ('inject' in t_lower or '注入' in t_lower):
        scene = '当目标存在用户可控的SQL查询参数时使用。'
    elif 'rate limit' in t_lower or '限流' in title:
        scene = '当目标存在业务逻辑限流缺失或可绕过的场景时使用。'
    else:
        scene = f'当需要应用"{title}"相关方法论进行安全测试时使用。'

    sentences = re.split(r'[.。!！?\n]', fulltext)
    meaningful = [s.strip() for s in sentences if 20 < len(s.strip()) < 250]
    clean = lambda s: re.sub(r'^[-*•\s]+', '', s).strip()[:140]

    # Broad extraction: signals = attack surface / vulnerability indicators
    signal_kw = ['trigger', 'prerequisite', 'indicator', 'signal', 'vulnerability', 'vulnerable',
                 'attack', 'exploit', 'bypass', 'confusion', 'pollution', 'injection', 'wrapping',
                 'inconsistenc', 'flaw', 'weakness', 'exposure', 'affected', '漏洞', '攻击面', '绕过']
    check_kw = ['check', 'verify', 'validate', 'ensure', 'inspect', 'confirm', 'examine',
                'parser', 'signature', 'validation', 'canonicali', 'extract', 'decrypt',
                '检查', '验证', '确认', '校验', '解析']
    step_kw = ['step', 'first', 'then', 'next', 'finally', 'redirect', 'generate', 'send',
               'request', 'response', 'intercept', 'modify', 'craft', 'inject', 'submit',
               '步骤', '首先', '然后', '最后', '构造', '发送', '拦截']
    pitfall_kw = ['pitfall', 'mistake', 'avoid', 'error', 'caution', 'warning', 'not',
                  'cannot', 'impossible', 'fail', 'incorrect', '误区', '避免', '注意', '不能']

    for s in meaningful:
        sl = s.lower()
        c = clean(s)
        if not c or len(c) < 15:
            continue
        if any(kw in sl for kw in signal_kw) and len(signals) < 5:
            signals.append(c)
        elif any(kw in sl for kw in check_kw) and len(checks) < 6:
            checks.append(c)
        elif any(kw in sl for kw in step_kw) and len(steps) < 6:
            steps.append(c)
        elif any(kw in sl for kw in pitfall_kw) and len(pitfalls) < 4:
            pitfalls.append(c)

    # Extract code/command examples
    code_blocks = re.findall(r'```[^\n]*\n(.*?)```', fulltext, re.S)
    tool_commands = []
    for block in code_blocks[:5]:
        for line in block.strip().splitlines()[:2]:
            line = line.strip()
            if line and 10 < len(line) < 150 and not line.startswith('#'):
                tool_commands.append(f'`{line[:100]}`')
    if tool_commands:
        checks.append(f'参考命令: {"; ".join(tool_commands[:3])}')

    cves = re.findall(r'CVE-\d{4}-\d{4,}', fulltext)
    if cves:
        signals.insert(0, f'涉及CVE: {", ".join(set(cves[:3]))}')

    # Extract section headings as structural hints
    headings = re.findall(r'^\s*#{1,3}\s+(.+)', fulltext, re.M)
    sec_hints = [h.strip() for h in headings if 5 < len(h.strip()) < 80
                 and not re.search(r'table of contents|references|timeline|about|related', h, re.I)]
    if sec_hints and len(checks) < 3:
        checks.append(f'文章涵盖章节: {", ".join(sec_hints[:5])}')

    if not signals:
        signals = ['目标出现与该技能相关的攻击面特征', '存在可被利用的配置或逻辑缺陷']
    if not checks:
        checks = ['梳理攻击面和入口点', '验证前置条件是否满足', '确认利用路径的可行性和影响范围']
    if not steps:
        steps = ['识别入口点与可控参数', '构造最小验证请求', '确认影响范围并记录复现路径']
    if not pitfalls:
        pitfalls = ['只看表面结果不验证根因', '忽略环境差异导致的误判']
    if not output_template:
        output_template = ['入口点与攻击面', '最小验证路径', '影响范围', '修复建议']

    return {
        'scene': scene,
        'signals': signals[:5],
        'checks': checks[:6],
        'steps': steps[:6],
        'pitfalls': pitfalls[:4],
        'output': output_template if output_template else ['入口点与攻击面', '最小验证路径', '影响范围', '修复建议'],
    }


draft_dir = Path(sys.argv[1])
outdir = Path(sys.argv[2])
index_file = Path(sys.argv[3])
learning_dir = Path(sys.argv[4])
raw_drafts = sorted([p for p in draft_dir.glob('*.md') if p.name not in {'INDEX.md', 'PROMOTED_INDEX.md', 'recon-discovery-autoupdate.md'}])

def norm_key(path: Path):
    key = path.stem.lower().replace(' ', '').replace('-', '').replace('_', '')
    title = ''
    try:
        txt = path.read_text(encoding='utf-8', errors='ignore')
        m = re.search(r'^#(?:\s+技能草稿:|\s+)(.+)$', txt, re.M)
        title = (m.group(1).strip() if m else path.stem).lower()
    except Exception:
        title = path.stem.lower()
    title = title.replace(' ', '').replace('-', '').replace('_', '')
    merged = title or key
    return merged

buckets = {}
for path in raw_drafts:
    buckets.setdefault(norm_key(path), []).append(path)

drafts = []
for _, group in sorted(buckets.items()):
    winner = max(group, key=lambda p: p.stat().st_size)
    drafts.append(winner)
    if len(group) > 1:
        skipped = ', '.join(p.name for p in group if p != winner)
        print(f'[WARN] duplicate drafts skipped; keep={winner.name}; skip={skipped}')

index_lines = ['# 正式技能索引', '', '> 由 `scripts/formalize-skill-drafts.sh` 自动生成。', '']
count = 0

for draft in drafts:
    data = parse_draft(draft)
    out = outdir / draft.name

    # Try to fetch fulltext for the primary source
    fulltext = ''
    for source_title in data['sources'][:2]:
        link = find_source_link(source_title, learning_dir)
        if link:
            print(f'[INFO] Fetching fulltext for "{source_title[:50]}" from {link[:80]}')
            fulltext = fetch_fulltext_jina(link)
            if fulltext:
                print(f'[OK] Got {len(fulltext)} chars')
                break
            time.sleep(1)

    t_lower = data['title'].lower()
    vuln_type = 'generic'
    if 'xss' in t_lower: vuln_type = 'XSS'
    elif 'upload' in t_lower or '文件上传' in data['title']: vuln_type = '文件上传'
    elif '认证' in data['title'] or 'saml' in t_lower or 'oauth' in t_lower: vuln_type = '认证'
    elif 'rce' in t_lower: vuln_type = 'RCE'
    elif 'sql' in t_lower: vuln_type = 'SQL'

    if fulltext:
        profile = extract_skill_from_fulltext(data['title'], fulltext, vuln_type)
        source_note = '基于原文深度提炼'
    else:
        profile = extract_skill_from_fulltext(data['title'], '', vuln_type)
        source_note = '基于标题和已有证据生成，待后续补充原文提炼'

    lines = [
        f'# {data["title"]}',
        '',
        f'> 提炼方式: {source_note}',
        '',
        '## 适用场景',
        f'- {profile["scene"]}',
        '',
        '## 触发信号',
    ]
    for item in profile['signals']:
        lines.append(f'- {item}')
    lines.extend(['', '## 核心检查清单'])
    for item in profile['checks']:
        lines.append(f'- {item}')
    lines.extend(['', '## 最小验证步骤'])
    for i, item in enumerate(profile['steps'], 1):
        lines.append(f'{i}. {item}')
    lines.extend(['', '## 常见误区'])
    for item in profile['pitfalls']:
        lines.append(f'- {item}')
    lines.extend(['', '## 产出模板'])
    for item in profile['output']:
        lines.append(f'- {item}')
    lines.extend(['', '## 来源条目'])
    for item in data['sources'] or ['-']:
        lines.append(f'- {item}')
    lines.extend(['', '## 证据备注'])
    for item in data['evidence'] or ['暂无证据备注']:
        lines.append(f'- {item}')
    lines.extend(['', '## 维护要求', '- 当出现新的同类案例时，补充新的绕过方式、验证路径和失败样本。'])
    out.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    index_lines.append(f'- `{out.relative_to(outdir.parent.parent)}` | 来源草稿: `{draft.name}` | 来源条目 {len(data["sources"])} 条 | {source_note}')
    count += 1
    time.sleep(0.5)

index_file.write_text('\n'.join(index_lines) + '\n', encoding='utf-8')
print(f'[OK] 已晋升正式技能 {count} 份')
PY2

bash "$WS/scripts/update-capability-registry.sh"

# ── 晋升后自动更新 agent SOUL 工具清单 ──────────────────────────────────────
python3 - "$WS/memory/runtime/capability-registry.json" "$WS/agents" "$WS" << 'SOUL_PY'
from pathlib import Path
import re, sys

registry_path = Path(sys.argv[1])
agents_dir    = Path(sys.argv[2])
ws            = Path(sys.argv[3])

import json

registry = json.loads(registry_path.read_text(encoding='utf-8')) if registry_path.exists() else {'capabilities': []}
updated_agents = set()
for item in registry.get('capabilities', []):
    agent_id = item.get('primary_agent')
    if agent_id not in {'recon', 'exploit', 'evolution'}:
        continue
    if f'{agent_id}_soul' not in item.get('sync_targets', []):
        continue
    title = item.get('title', item.get('id', 'unknown'))
    script_refs = item.get('script_refs', [])
    entries = [('- `' + s + '` (来自技能 ' + title + ')') for s in script_refs[:2]]
    if not entries:
        entries = ['- `' + item.get('id', 'capability') + '`']
    souls = [
        agents_dir / agent_id / 'SOUL.md',
        ws / 'agents' / agent_id / 'SOUL.md',
    ]
    ws_soul = ws.parent / ('workspace-' + agent_id) / 'SOUL.md'
    if ws_soul.exists():
        souls.append(ws_soul)
    for soul_path in souls:
        if not soul_path.exists():
            continue
        soul_text = soul_path.read_text(encoding='utf-8')
        if title in soul_text or (script_refs and script_refs[0] in soul_text):
            continue
        if '## 工具清单' in soul_text:
            marker = '## 工具清单'
            idx = soul_text.find(marker)
            next_sec = soul_text.find('\n## ', idx + len(marker))
            insert_pos = next_sec if next_sec != -1 else len(soul_text)
            addition = ''.join(e + '\n' for e in entries)
            soul_text = soul_text[:insert_pos] + addition + soul_text[insert_pos:]
            soul_path.write_text(soul_text, encoding='utf-8')
            updated_agents.add(agent_id + ':' + soul_path.name)

if updated_agents:
    print('[OK] 已更新 SOUL 工具清单: ' + ', '.join(sorted(updated_agents)))
else:
    print('[OK] 所有 SOUL 工具清单已是最新')
SOUL_PY
bash "$WS/scripts/sync-recon-discovery.sh"
bash "$WS/scripts/evaluate-all-role-decisions.sh"
