#!/usr/bin/env python3
from __future__ import annotations

from pathlib import Path
import datetime as dt
import json
import re

WS = Path(__file__).resolve().parents[1]
OUTDIR = WS / 'tools' / 'payload-knowledgebase'
OUTFILE = OUTDIR / 'catalog.v1.json'
TASK_REGISTRY = WS / 'memory' / 'runtime' / 'task-registry.json'
PLUGIN_MARKETPLACE = WS / '.claude-plugin' / 'marketplace.json'

LEARNING_FIELD_ORDER = [
    '标题', '链接', '来源平台', '作者 / 发布者', '发布时间', '主题分类', '漏洞类型 / 研究方向',
    '核心思路', '关键技术点', '关键工具 / 命令 / 项目', '是否值得复现', '是否值得写入长期记忆',
    '是否值得提升到 skills/', '可信度等级'
]

CATEGORY_RULES = [
    ('payload-knowledgebase', ['payloader', 'payload', '知识库', '攻击链', '产品化', '速查平台']),
    ('auth-security', ['认证', '授权', 'oauth', 'saml', 'jwt', '登录', 'auth']),
    ('xss', ['xss', '跨站脚本']),
    ('sqli', ['sql 注入', 'sqli', 'nosql', '注入']),
    ('file-security', ['文件上传', '上传', 'zip slip', '文件']),
    ('rce', ['rce', 'remote code', '命令执行']),
    ('intranet-security', ['内网', 'winrm', '横向移动', 'adcs', '域攻击']),
    ('tooling', ['工具', '自动化', '命令', '扫描', 'pocsuite', 'burp', 'nmap']),
    ('web-security', ['web 漏洞', 'web安全', 'web 攻击', 'ssrf', 'ssti', 'xxe', 'csrf']),
]

TOP_LEVEL_LABELS = {
    'auth-security': '认证与授权',
    'xss': 'XSS',
    'sqli': 'SQL 注入',
    'file-security': '文件安全',
    'rce': '远程代码执行',
    'payload-knowledgebase': '载荷知识库产品化',
    'intranet-security': '内网渗透',
    'tooling': '工具与自动化',
    'web-security': 'Web 安全',
    'general': '通用方法论',
}

EXCLUDED_SCRIPT_VARS = {
    'WS', 'SELF_TEST', 'SKILL_FILE', 'OUTDIR', 'TASK_NAME', 'STAMP', 'OUTFILE',
    'TARGET_SLUG', 'TAG_SLUG', 'BASE', 'MATRIX_FILE', 'HEADER_FILE'
}

CORE_RUNTIME_TASK_IDS = {
    'scripts/agent-eval.sh': 'validate-system',
    'scripts/release-gate.sh': 'release-gate-nextgen',
    'scripts/kernel-advisor.sh': 'kernel-advisor',
}


def slugify(text: str) -> str:
    text = text.strip().lower()
    text = re.sub(r'[^a-z0-9\u4e00-\u9fff]+', '-', text)
    text = re.sub(r'-+', '-', text).strip('-')
    return text or 'entry'


def split_tokens(raw: str) -> list[str]:
    if not raw or raw == '待提炼':
        return []
    parts = re.split(r'[;,/|]|\s{2,}|；|、|，', raw)
    tokens = []
    for part in parts:
        part = part.strip().strip('`')
        if part and part not in {'待提炼', '暂无'}:
            tokens.append(part)
    return tokens


def classify(*values: str) -> tuple[str, list[str]]:
    corpus = ' '.join(values).lower()
    tags: list[str] = []
    for category, keywords in CATEGORY_RULES:
        if any(keyword.lower() in corpus for keyword in keywords):
            tags.append(category)
    if not tags:
        tags.append('general')
    return tags[0], tags


def section_block(text: str, heading: str) -> str:
    pattern = rf'^##\s+{re.escape(heading)}\s*$'
    match = re.search(pattern, text, re.M)
    if not match:
        return ''
    start = match.end()
    next_match = re.search(r'^##\s+', text[start:], re.M)
    end = start + next_match.start() if next_match else len(text)
    return text[start:end].strip()


def bullet_lines(block: str) -> list[str]:
    lines = []
    for raw in block.splitlines():
        raw = raw.strip()
        if raw.startswith('- '):
            lines.append(raw[2:].strip())
    return lines


def numbered_lines(block: str) -> list[str]:
    lines = []
    for raw in block.splitlines():
        raw = raw.strip()
        m = re.match(r'^\d+\.\s+(.*)$', raw)
        if m:
            lines.append(m.group(1).strip())
    return lines


def parse_learning_file(path: Path) -> list[dict]:
    text = path.read_text(encoding='utf-8', errors='ignore')
    matches = list(re.finditer(r'^##\s+条目\s+(\d+)\s*$', text, re.M))
    items = []
    for idx, match in enumerate(matches):
        start = match.end()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else text.find('\n## 今日结论', start)
        if end == -1:
            end = len(text)
        block = text[start:end]
        fields = {}
        for field in LEARNING_FIELD_ORDER:
            field_match = re.search(rf'^-\s+{re.escape(field)}:\s*(.*)$', block, re.M)
            fields[field] = field_match.group(1).strip() if field_match else ''
        title = fields.get('标题', '').strip()
        if not title:
            continue
        top_level, tags = classify(
            fields.get('主题分类', ''),
            fields.get('漏洞类型 / 研究方向', ''),
            title,
            fields.get('核心思路', ''),
            fields.get('关键技术点', ''),
        )
        command_tokens = split_tokens(fields.get('关键工具 / 命令 / 项目', ''))
        references = []
        if fields.get('链接'):
            references.append(fields['链接'])
        items.append({
            'id': f'learning-{path.stem}-{match.group(1)}-{slugify(title)}',
            'kind': 'learning',
            'title': title,
            'top_level_category': top_level,
            'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
            'tags': sorted(set(tags + split_tokens(fields.get('主题分类', '')) + split_tokens(fields.get('漏洞类型 / 研究方向', '')))),
            'summary': fields.get('核心思路', ''),
            'principle': fields.get('关键技术点', ''),
            'steps': [],
            'commands': command_tokens,
            'variables': [],
            'attack_chain': [],
            'defenses': [],
            'references': references,
            'related_files': [str(path.relative_to(WS))],
            'source': {
                'file': str(path.relative_to(WS)),
                'date': path.stem,
                'platform': fields.get('来源平台', ''),
                'author': fields.get('作者 / 发布者', ''),
                'published_at': fields.get('发布时间', ''),
                'credibility': fields.get('可信度等级', ''),
                'worth_reproducing': fields.get('是否值得复现', ''),
                'worth_promoting': fields.get('是否值得提升到 skills/', ''),
            },
        })
    return items


def parse_skill_file(path: Path) -> dict | None:
    text = path.read_text(encoding='utf-8', errors='ignore')
    title_match = re.search(r'^#\s+(.+)$', text, re.M)
    title = title_match.group(1).strip() if title_match else path.stem
    if title == 'INDEX':
        return None
    summary_lines = bullet_lines(section_block(text, '适用场景'))
    principle_lines = bullet_lines(section_block(text, '核心检查清单'))
    steps = numbered_lines(section_block(text, '最小验证步骤'))
    output = bullet_lines(section_block(text, '产出模板'))
    references = bullet_lines(section_block(text, '来源条目'))
    evidence = bullet_lines(section_block(text, '证据备注'))
    top_level, tags = classify(title, ' '.join(summary_lines), ' '.join(principle_lines), ' '.join(references))
    variables = sorted(set(re.findall(r'`([A-Z][A-Z0-9_]{2,})`', text)))
    return {
        'id': f'skill-{slugify(path.stem)}',
        'kind': 'skill',
        'title': title,
        'top_level_category': top_level,
        'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
        'tags': sorted(set(tags + ['skill', path.stem])),
        'summary': '；'.join(summary_lines[:2]),
        'principle': '；'.join(principle_lines[:3]),
        'steps': steps,
        'commands': [],
        'variables': variables,
        'attack_chain': output,
        'defenses': [item for item in output if '修复' in item or '防御' in item],
        'references': references + evidence,
        'related_files': [str(path.relative_to(WS))],
        'source': {
            'file': str(path.relative_to(WS)),
            'type': 'promoted-skill',
        },
    }


def parse_script_file(path: Path) -> dict | None:
    if path.name == 'INDEX.md':
        return None
    text = path.read_text(encoding='utf-8', errors='ignore')
    task_match = re.search(r'^TASK_NAME="([^"]+)"', text, re.M)
    title = task_match.group(1).strip() if task_match else path.stem
    skill_match = re.search(r'^SKILL_FILE="\$WS/(.+?)"', text, re.M)
    skill_file = skill_match.group(1).strip() if skill_match else ''
    usage_match = re.search(r"usage\(\).*?cat <<'EOF'\n(.*?)\nEOF", text, re.S)
    usage = usage_match.group(1).strip() if usage_match else f'bash {path.name}'
    vars_found = []
    for name in re.findall(r'^([A-Z][A-Z0-9_]{2,})=', text, re.M):
        if name not in EXCLUDED_SCRIPT_VARS and name not in vars_found:
            vars_found.append(name)
    checklist = []
    for line in re.findall(r'echo "- \[ \] (.+?)"', text):
        checklist.append(line)
    top_level, tags = classify(title, usage, ' '.join(checklist), path.name)
    related = [str(path.relative_to(WS))]
    if skill_file:
        related.append(skill_file)
    return {
        'id': f'script-{slugify(path.stem)}',
        'kind': 'script',
        'title': title,
        'top_level_category': top_level,
        'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
        'tags': sorted(set(tags + ['script', path.stem])),
        'summary': usage,
        'principle': '；'.join(checklist[:3]),
        'steps': checklist,
        'commands': [path.name],
        'variables': vars_found,
        'attack_chain': [],
        'defenses': [],
        'references': [skill_file] if skill_file else [],
        'related_files': related,
        'source': {
            'file': str(path.relative_to(WS)),
            'type': 'promoted-script',
        },
    }








def extract_trigger_suggestions(package_dir: Path, description: str) -> dict:
    explicit = []
    implicit = []
    desc = description.strip()
    trigger_ref = package_dir / 'references' / 'trigger-strategy.md'
    if trigger_ref.exists():
        mode = ''
        for raw in trigger_ref.read_text(encoding='utf-8', errors='ignore').splitlines():
            line = raw.strip()
            if not line:
                continue
            lower = line.lower()
            if lower.startswith('## explicit'):
                mode = 'explicit'
                continue
            if lower.startswith('## implicit'):
                mode = 'implicit'
                continue
            if line.startswith('- '):
                item = line[2:].strip()
                if mode == 'explicit':
                    explicit.append(item)
                elif mode == 'implicit':
                    implicit.append(item)
    if not explicit and desc:
        explicit.extend([part.strip() for part in re.split(r'[.,;；，]', desc) if part.strip()][:4])
    return {
        'description': desc,
        'explicit_keywords': explicit[:10],
        'implicit_intents': implicit[:10],
    }


def build_install_suggestion(package_dir: Path, plugin_meta: dict) -> dict:
    plugin_name = plugin_meta.get('name', package_dir.name)
    rel_dir = f'./{package_dir.relative_to(WS).as_posix()}'
    rel_plugin = f'{rel_dir}/.claude-plugin/plugin.json'
    return {
        'plugin_name': plugin_name,
        'source_dir': rel_dir,
        'plugin_manifest': rel_plugin,
        'marketplace': 'openclaw-local-marketplace' if PLUGIN_MARKETPLACE.exists() else '',
        'recommended_mode': 'local-marketplace' if PLUGIN_MARKETPLACE.exists() else 'direct-plugin-dir',
        'install_hint': f'从本地市场安装 {plugin_name}，或直接使用目录 {rel_dir} 作为插件来源。',
    }

def parse_skill_package(skill_md_path: Path) -> dict | None:
    if not skill_md_path.exists():
        return None
    package_dir = skill_md_path.parent
    text = skill_md_path.read_text(encoding='utf-8', errors='ignore')

    frontmatter = {}
    if text.startswith('---\n'):
        parts = text.split('---\n', 2)
        if len(parts) >= 3:
            for raw in parts[1].splitlines():
                if ':' in raw:
                    key, value = raw.split(':', 1)
                    frontmatter[key.strip()] = value.strip().strip('"')
    body = text.split('---', 2)[-1] if text.startswith('---') else text
    title_match = re.search(r'^#\s+(.+)$', body, re.M)
    title = title_match.group(1).strip() if title_match else package_dir.name
    description = frontmatter.get('description', '')
    top_level, tags = classify(title, description, package_dir.name)

    plugin_manifest = package_dir / '.claude-plugin' / 'plugin.json'
    plugin_meta = json.loads(plugin_manifest.read_text(encoding='utf-8')) if plugin_manifest.exists() else {}
    plugin_keywords = plugin_meta.get('keywords', []) if isinstance(plugin_meta.get('keywords', []), list) else []
    top_level, tags = classify(title, description, ' '.join(plugin_keywords), package_dir.name)
    trigger_suggestion = extract_trigger_suggestions(package_dir, description)
    install_suggestion = build_install_suggestion(package_dir, plugin_meta)

    references = []
    if plugin_meta.get('name'):
        references.append(f"plugin:{plugin_meta['name']}")
    if plugin_meta.get('version'):
        references.append(f"version:{plugin_meta['version']}")

    related_files = [str(skill_md_path.relative_to(WS))]
    for sub in ['.claude-plugin/plugin.json', 'scripts', 'references', 'knowledge', 'categories', 'assets']:
        candidate = package_dir / sub
        if candidate.exists():
            related_files.append(str(candidate.relative_to(WS)))

    steps = []
    for line in body.splitlines():
        line = line.strip()
        if line.startswith('- '):
            steps.append(line[2:].strip())
        m = re.match(r'^\d+\.\s+(.*)$', line)
        if m:
            steps.append(m.group(1).strip())
    steps = steps[:8]

    variables = sorted(set(re.findall(r'`([A-Z][A-Z0-9_]{2,})`', body)))

    summary = description or title
    principle_lines = []
    if (package_dir / 'references').exists():
        principle_lines.append('包含 references 层')
    if (package_dir / 'knowledge').exists():
        principle_lines.append('包含 knowledge 层')
    if (package_dir / 'categories').exists():
        principle_lines.append('包含 categories 层')
    if plugin_meta.get('description'):
        principle_lines.append(plugin_meta['description'])

    return {
        'id': f'package-skill-{slugify(package_dir.name)}',
        'kind': 'skill',
        'title': title,
        'top_level_category': top_level,
        'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
        'tags': sorted(set(tags + ['skill', 'skill-package', package_dir.name] + plugin_keywords)),
        'summary': summary,
        'principle': '；'.join(principle_lines[:4]),
        'steps': steps,
        'commands': [],
        'variables': variables,
        'attack_chain': [],
        'defenses': [],
        'references': references,
        'related_files': related_files,
        'install_suggestion': install_suggestion,
        'trigger_suggestion': trigger_suggestion,
        'source': {
            'file': str(skill_md_path.relative_to(WS)),
            'type': 'skill-package',
            'package_name': package_dir.name,
        },
    }


def parse_marketplace_entry(marketplace_path: Path, item: dict) -> dict | None:
    name = item.get('name', '').strip()
    if not name:
        return None
    description = item.get('description', '')
    keywords = item.get('keywords', []) if isinstance(item.get('keywords', []), list) else []
    top_level, tags = classify(name, description, ' '.join(keywords))
    related_files = [str(marketplace_path.relative_to(WS))]
    package_dir = None
    if item.get('source'):
        related_files.append(item['source'])
        candidate = (WS / item['source'].replace('./', '')).resolve()
        if candidate.exists():
            package_dir = candidate
    trigger_suggestion = extract_trigger_suggestions(package_dir, description) if package_dir else {
        'description': description,
        'explicit_keywords': keywords[:10],
        'implicit_intents': [],
    }
    install_suggestion = {
        'plugin_name': name,
        'source_dir': item.get('source', ''),
        'plugin_manifest': (str((Path(item.get('source', '')) / '.claude-plugin' / 'plugin.json')).replace('\\', '/')) if item.get('source') else '',
        'marketplace': json.loads(marketplace_path.read_text(encoding='utf-8')).get('name', ''),
        'recommended_mode': 'local-marketplace',
        'install_hint': f'从本地 marketplace 安装 {name}，来源 {item.get("source", "") }。',
    }
    return {
        'id': f'marketplace-{slugify(name)}',
        'kind': 'skill',
        'title': name,
        'top_level_category': top_level,
        'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
        'tags': sorted(set(tags + ['skill', 'marketplace-entry'] + keywords)),
        'summary': description,
        'principle': '本地市场清单条目；用于技能分发与安装发现层。',
        'steps': [],
        'commands': [],
        'variables': [],
        'attack_chain': [],
        'defenses': [],
        'references': [f"source:{item.get('source', '')}", f"category:{item.get('category', '')}"],
        'related_files': related_files,
        'install_suggestion': install_suggestion,
        'trigger_suggestion': trigger_suggestion,
        'source': {
            'file': str(marketplace_path.relative_to(WS)),
            'type': 'marketplace-entry',
            'marketplace': marketplace_path.name,
        },
    }

def load_task_registry_map() -> dict[str, dict]:
    if not TASK_REGISTRY.exists():
        return {}
    data = json.loads(TASK_REGISTRY.read_text(encoding='utf-8'))
    return {item.get('id', ''): item for item in data.get('tasks', []) if item.get('id')}


def parse_runtime_script_file(path: Path, task_meta: dict) -> dict | None:
    if not path.exists():
        return None
    text = path.read_text(encoding='utf-8', errors='ignore')
    title = task_meta.get('name') or path.stem
    command = task_meta.get('command') or f'bash {path.relative_to(WS).as_posix()}'
    change_type = task_meta.get('change_type', 'task')
    goal_ids = task_meta.get('goal_ids', [])
    verification_plan = task_meta.get('verification_plan', [])
    output_globs = task_meta.get('output_globs', [])
    target_paths = task_meta.get('target_paths', [])
    required_commands = task_meta.get('required_commands', [])
    success_markers = task_meta.get('success_markers', [])

    vars_found = []
    for name in re.findall(r'^([A-Z][A-Z0-9_]{2,})=', text, re.M):
        if name not in EXCLUDED_SCRIPT_VARS and name not in vars_found:
            vars_found.append(name)

    steps = []
    if verification_plan:
        steps.extend([f'执行验证层: {item}' for item in verification_plan])
    if success_markers:
        steps.extend([f'检查成功标记: {item}' for item in success_markers[:3]])
    elif output_globs:
        steps.extend([f'检查输出产物: {item}' for item in output_globs[:3]])

    principle_parts = []
    if task_meta.get('execution_mode'):
        principle_parts.append(f"执行模式: {task_meta['execution_mode']}")
    if change_type:
        principle_parts.append(f'变更类型: {change_type}')
    if goal_ids:
        principle_parts.append('目标对齐: ' + ', '.join(goal_ids))
    if required_commands:
        principle_parts.append('依赖命令: ' + ', '.join(required_commands[:6]))

    summary_parts = [command]
    if verification_plan:
        summary_parts.append('verification=' + ','.join(verification_plan))
    if target_paths:
        summary_parts.append('targets=' + ','.join(target_paths[:3]))

    top_level, tags = classify(
        title,
        command,
        change_type,
        ' '.join(goal_ids),
        ' '.join(target_paths),
        ' '.join(output_globs),
    )
    if top_level == 'general' and change_type in {'verification', 'release', 'knowledge', 'execution'}:
        top_level = 'tooling'
        tags = ['tooling'] + [tag for tag in tags if tag != 'tooling']
    related_files = [str(path.relative_to(WS))]
    for item in output_globs + target_paths:
        if item and item not in related_files:
            related_files.append(item)

    references = []
    if goal_ids:
        references.extend([f'goal:{goal}' for goal in goal_ids])
    if task_meta.get('id'):
        references.append(f"task:{task_meta['id']}")

    return {
        'id': f"runtime-script-{slugify(task_meta.get('id', path.stem))}",
        'kind': 'script',
        'title': title,
        'top_level_category': top_level,
        'top_level_label': TOP_LEVEL_LABELS.get(top_level, '通用方法论'),
        'tags': sorted(set(tags + ['script', 'runtime-script', change_type] + goal_ids)),
        'summary': ' | '.join(summary_parts),
        'principle': '；'.join(principle_parts[:4]),
        'steps': steps,
        'commands': [command, path.name],
        'variables': vars_found,
        'attack_chain': [],
        'defenses': [],
        'references': references,
        'related_files': related_files,
        'source': {
            'file': str(path.relative_to(WS)),
            'type': 'runtime-script',
            'task_id': task_meta.get('id', ''),
        },
    }

def build_catalog() -> dict:
    task_registry_map = load_task_registry_map()

    learning_entries = []
    for path in sorted((WS / 'memory' / 'learning').glob('????-??-??.md')):
        learning_entries.extend(parse_learning_file(path))

    skill_entries = []
    for path in sorted((WS / 'skills' / 'promoted').glob('*.md')):
        item = parse_skill_file(path)
        if item:
            skill_entries.append(item)

    package_skill_entries = []
    for path in sorted((WS / 'skills').glob('*/SKILL.md')):
        item = parse_skill_package(path)
        if item:
            package_skill_entries.append(item)

    marketplace_entries = []
    if PLUGIN_MARKETPLACE.exists():
        marketplace = json.loads(PLUGIN_MARKETPLACE.read_text(encoding='utf-8'))
        for plugin in marketplace.get('plugins', []):
            item = parse_marketplace_entry(PLUGIN_MARKETPLACE, plugin)
            if item:
                marketplace_entries.append(item)

    script_entries = []
    for path in sorted((WS / 'scripts' / 'promoted').glob('*.sh')):
        item = parse_script_file(path)
        if item:
            script_entries.append(item)

    runtime_script_entries = []
    for rel_path, task_id in CORE_RUNTIME_TASK_IDS.items():
        item = parse_runtime_script_file(WS / rel_path, task_registry_map.get(task_id, {'id': task_id}))
        if item:
            runtime_script_entries.append(item)

    skill_to_scripts: dict[str, list[str]] = {}
    for entry in script_entries + runtime_script_entries:
        for rel in entry['related_files']:
            if rel.startswith('skills/promoted/'):
                skill_to_scripts.setdefault(rel, []).append(entry['source']['file'])

    for entry in skill_entries:
        rel = entry['source']['file']
        linked = skill_to_scripts.get(rel, [])
        for script_file in linked:
            if script_file not in entry['related_files']:
                entry['related_files'].append(script_file)

    entries = learning_entries + skill_entries + package_skill_entries + marketplace_entries + script_entries + runtime_script_entries
    entries.sort(key=lambda item: (item['kind'], item['top_level_category'], item['title'].lower()))

    category_counts: dict[str, int] = {}
    kind_counts: dict[str, int] = {}
    for entry in entries:
        category_counts[entry['top_level_category']] = category_counts.get(entry['top_level_category'], 0) + 1
        kind_counts[entry['kind']] = kind_counts.get(entry['kind'], 0) + 1

    categories = [
        {
            'id': category,
            'label': TOP_LEVEL_LABELS.get(category, category),
            'entry_count': count,
        }
        for category, count in sorted(category_counts.items(), key=lambda item: (-item[1], item[0]))
    ]

    return {
        'version': '1.0.0',
        'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'generator': 'scripts/export-payload-knowledgebase.py',
        'sources': {
            'learning_files': len(list((WS / 'memory' / 'learning').glob('????-??-??.md'))),
            'promoted_skill_files': len([p for p in (WS / 'skills' / 'promoted').glob('*.md') if p.name != 'INDEX.md']),
            'skill_package_files': len(package_skill_entries),
            'marketplace_entries': len(marketplace_entries),
            'promoted_script_files': len(list((WS / 'scripts' / 'promoted').glob('*.sh'))),
            'runtime_script_files': len(runtime_script_entries),
            'entry_counts_by_kind': kind_counts,
        },
        'categories': categories,
        'entries': entries,
    }


def main() -> None:
    OUTDIR.mkdir(parents=True, exist_ok=True)
    catalog = build_catalog()
    OUTFILE.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({
        'outfile': str(OUTFILE.relative_to(WS)),
        'entry_count': len(catalog['entries']),
        'categories': catalog['categories'],
    }, ensure_ascii=False))


if __name__ == '__main__':
    main()
