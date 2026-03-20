#!/usr/bin/env python3
from __future__ import annotations

from collections import Counter
from pathlib import Path
import argparse
import datetime as dt
import json
import re

WS = Path(__file__).resolve().parents[1]
RUNTIME = WS / 'memory' / 'runtime'
DEFAULT_CODE_INDEX = RUNTIME / 'code-index.json'
DEFAULT_CODE_PATHS = RUNTIME / 'code-paths.json'
DEFAULT_PAYLOAD_CONTEXT = RUNTIME / 'payload-task-context-latest.json'
DEFAULT_VULN_MAP = RUNTIME / 'vuln-family-map.json'
DEFAULT_TASK_REGISTRY = RUNTIME / 'task-registry.json'
DEFAULT_OUT_JSON = RUNTIME / 'audit-task-context-latest.json'
DEFAULT_OUT_MD = RUNTIME / 'audit-task-context-latest.md'

LANGUAGE_HINTS = {
    '.js': 'javascript',
    '.mjs': 'javascript',
    '.cjs': 'javascript',
    '.ts': 'typescript',
    '.tsx': 'typescript',
    '.py': 'python',
    '.go': 'go',
    '.java': 'java',
    '.php': 'php',
    '.rb': 'ruby',
}

FRAMEWORK_RULES = [
    ('express', lambda files, index, paths: any(src.get('type') == 'express_request' for item in index for src in item.get('sources', []))),
    ('python-web', lambda files, index, paths: any(src.get('type') == 'python_request' for item in index for src in item.get('sources', []))),
    ('node-fetch-workflows', lambda files, index, paths: any(sink.get('type') == 'http_outbound' and Path(item.get('file', '')).suffix in {'.js', '.ts'} for item in index for sink in item.get('sinks', []))),
    ('go-service', lambda files, index, paths: sum(1 for f in files if Path(f).suffix == '.go') >= 5),
    ('playwright', lambda files, index, paths: any('playwright' in f.lower() for f in files)),
]

SEVERITY_ORDER = {'critical': 4, 'high': 3, 'medium': 2, 'low': 1, 'info': 0}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description='Generate audit task context from code analysis artifacts.')
    parser.add_argument('--task-id', default='', help='Optional task id from task-registry.json')
    parser.add_argument('--code-index', default=str(DEFAULT_CODE_INDEX))
    parser.add_argument('--code-paths', default=str(DEFAULT_CODE_PATHS))
    parser.add_argument('--payload-context', default=str(DEFAULT_PAYLOAD_CONTEXT))
    parser.add_argument('--vuln-map', default=str(DEFAULT_VULN_MAP))
    parser.add_argument('--task-registry', default=str(DEFAULT_TASK_REGISTRY))
    parser.add_argument('--out-json', default=str(DEFAULT_OUT_JSON))
    parser.add_argument('--out-md', default=str(DEFAULT_OUT_MD))
    parser.add_argument('--limit-families', type=int, default=8)
    return parser.parse_args()


def load_json(path: Path, default):
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding='utf-8'))


def detect_languages(files: list[str]) -> list[dict]:
    counts: Counter[str] = Counter()
    for file in files:
        ext = Path(file).suffix.lower()
        lang = LANGUAGE_HINTS.get(ext)
        if lang:
            counts[lang] += 1
    ranked = [{'name': name, 'file_count': count} for name, count in counts.most_common()]
    return ranked or [{'name': 'unknown', 'file_count': 0}]


def detect_frameworks(files: list[str], code_index_items: list[dict], code_path_items: list[dict]) -> list[str]:
    found = []
    for name, rule in FRAMEWORK_RULES:
        try:
            if rule(files, code_index_items, code_path_items):
                found.append(name)
        except Exception:
            continue
    return found or ['unknown']


def summarize_counter(counter: Counter[str], limit: int, total: int | None = None) -> list[dict]:
    if total is None:
        total = sum(counter.values())
    rows = []
    for key, count in counter.most_common(limit):
        rows.append({
            'name': key,
            'count': count,
            'ratio': round(count / total, 4) if total else 0.0,
        })
    return rows


def build_family_summary(family_name: str, family_def: dict, code_index_items: list[dict], code_path_items: list[dict]) -> dict | None:
    domain_hits = [item for item in code_path_items if item.get('domain') in family_def.get('match_domains', [])]
    source_hits = Counter()
    sink_hits = Counter()
    guard_hits = Counter()

    for item in code_index_items:
        for source in item.get('sources', []):
            if source.get('type') in family_def.get('source_types', []):
                source_hits[source.get('type', 'unknown')] += 1
        for sink in item.get('sinks', []):
            if sink.get('type') in family_def.get('sink_types', []):
                sink_hits[sink.get('type', 'unknown')] += 1
        for guard in item.get('guards', []):
            if guard.get('type') in family_def.get('sanitizer_guards', []):
                guard_hits[guard.get('type', 'unknown')] += 1

    score = len(domain_hits) * 3 + sum(source_hits.values()) + sum(sink_hits.values())
    if score <= 0:
        return None

    evidence_files = []
    seen = set()
    for item in domain_hits[:10]:
        for path in item.get('evidence_files', []):
            if path not in seen:
                seen.add(path)
                evidence_files.append(path)

    return {
        'family': family_name,
        'severity': family_def.get('severity', 'medium'),
        'score': score,
        'domain_hit_count': len(domain_hits),
        'likely_sources': summarize_counter(source_hits, 4),
        'likely_sinks': summarize_counter(sink_hits, 4),
        'sanitizer_patterns': summarize_counter(guard_hits, 4),
        'verification_scripts': family_def.get('verification_scripts', []),
        'fix_patterns': family_def.get('fix_patterns', []),
        'report_rule': family_def.get('report_rule', ''),
        'evidence_files': evidence_files[:6],
    }


def pick_task(args: argparse.Namespace, payload_context: dict, task_registry: dict) -> dict:
    if args.task_id:
        for task in task_registry.get('tasks', []):
            if task.get('id') == args.task_id:
                return task
    if isinstance(payload_context.get('task'), dict) and payload_context['task'].get('id'):
        return payload_context['task']
    return {
        'id': 'ad-hoc-audit',
        'name': '临时源码审计上下文',
        'script': 'scripts/generate-audit-task-context.sh',
        'command': 'bash scripts/generate-audit-task-context.sh',
        'goal_ids': ['strengthen-verification'],
        'change_type': 'analysis',
    }


def build_markdown(payload: dict) -> str:
    languages_text = ', '.join([f"{row['name']}({row['file_count']})" for row in payload['language']])
    lines = [
        '# Audit Task Context',
        '',
        f"- Generated At: {payload['generated_at']}",
        f"- Task: {payload['task'].get('id','')} | {payload['task'].get('name','')}",
        f"- Languages: {languages_text}",
        f"- Frameworks: {', '.join(payload['framework'])}",
        f"- Family Count: {len(payload['vuln_families'])}",
        '',
        '## Likely Sources',
        ''
    ]
    for row in payload['likely_sources']:
        lines.append(f"- {row['name']}: {row['count']} ({row['ratio']:.2%})")
    lines.extend(['', '## Likely Sinks', ''])
    for row in payload['likely_sinks']:
        lines.append(f"- {row['name']}: {row['count']} ({row['ratio']:.2%})")
    lines.extend(['', '## Sanitizer Patterns', ''])
    for row in payload['sanitizer_patterns']:
        lines.append(f"- {row['name']}: {row['count']} ({row['ratio']:.2%})")
    lines.extend(['', '## Vulnerability Families', ''])
    for family in payload['vuln_families']:
        lines.append(f"### {family['family']}")
        lines.append('')
        lines.append(f"- Severity: {family['severity']}")
        lines.append(f"- Score: {family['score']}")
        lines.append(f"- Domain Hits: {family['domain_hit_count']}")
        lines.append(f"- Verification Scripts: {', '.join(family['verification_scripts']) or 'none'}")
        lines.append(f"- Report Rule: {family['report_rule']}")
        if family['fix_patterns']:
            lines.append(f"- Fix Patterns: {', '.join(family['fix_patterns'])}")
        if family['evidence_files']:
            lines.append(f"- Evidence Files: {', '.join(family['evidence_files'])}")
        lines.append('')
        lines.append('What / Why / How / Verification:')
        lines.append(f"- What: 优先检查与 `{family['family']}` 相关的 source/sink 路径和命中的证据文件。")
        lines.append(f"- Why: 当前命中 `{family['domain_hit_count']}` 条同域候选，说明该漏洞族在本次任务中具备较高相关性。")
        lines.append(f"- How: 按 `{', '.join(family['fix_patterns']) or '最小修复'}` 方式生成整改建议。")
        lines.append(f"- Verification: 先跑 `{', '.join(family['verification_scripts']) or 'manual verification'}`，再决定是否进入正式报告。")
        lines.append('')
    lines.extend(['## Evidence Priority', ''])
    for item in payload['evidence_priority']:
        lines.append(f"- {item['family']} ({item['severity']}, score={item['score']})")
    lines.append('')
    return '\n'.join(lines) + '\n'


def main() -> None:
    args = parse_args()
    code_index_path = Path(args.code_index)
    code_paths_path = Path(args.code_paths)
    payload_context_path = Path(args.payload_context)
    vuln_map_path = Path(args.vuln_map)
    task_registry_path = Path(args.task_registry)
    out_json = Path(args.out_json)
    out_md = Path(args.out_md)

    code_index = load_json(code_index_path, {'items': []})
    code_paths = load_json(code_paths_path, {'items': []})
    payload_context = load_json(payload_context_path, {})
    vuln_map = load_json(vuln_map_path, {'families': {}})
    task_registry = load_json(task_registry_path, {'tasks': []})

    code_index_items = code_index.get('items', [])
    code_path_items = code_paths.get('items', [])
    files = [item.get('file', '') for item in code_index_items if item.get('file')]

    languages = detect_languages(files)
    frameworks = detect_frameworks(files, code_index_items, code_path_items)

    source_counter: Counter[str] = Counter()
    sink_counter: Counter[str] = Counter()
    guard_counter: Counter[str] = Counter()
    for item in code_index_items:
        for source in item.get('sources', []):
            source_counter[source.get('type', 'unknown')] += 1
        for sink in item.get('sinks', []):
            sink_counter[sink.get('type', 'unknown')] += 1
        for guard in item.get('guards', []):
            guard_counter[guard.get('type', 'unknown')] += 1

    family_rows = []
    for family_name, family_def in vuln_map.get('families', {}).items():
        row = build_family_summary(family_name, family_def, code_index_items, code_path_items)
        if row:
            family_rows.append(row)

    family_rows.sort(key=lambda item: (-SEVERITY_ORDER.get(item['severity'], 0), -item['score'], item['family']))
    family_rows = family_rows[:args.limit_families]

    verification_scripts = []
    fix_patterns = []
    for row in family_rows:
        for script in row.get('verification_scripts', []):
            if script not in verification_scripts:
                verification_scripts.append(script)
        for fix in row.get('fix_patterns', []):
            if fix not in fix_patterns:
                fix_patterns.append(fix)

    evidence_priority = [
        {'family': row['family'], 'severity': row['severity'], 'score': row['score']}
        for row in family_rows
    ]

    task = pick_task(args, payload_context, task_registry)
    payload = {
        'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'task': {
            'id': task.get('id', ''),
            'name': task.get('name', ''),
            'script': task.get('script', ''),
            'command': task.get('command', ''),
            'goal_ids': task.get('goal_ids', []),
            'change_type': task.get('change_type', ''),
        },
        'inputs': {
            'code_index': str(code_index_path),
            'code_paths': str(code_paths_path),
            'payload_context': str(payload_context_path),
            'vuln_map': str(vuln_map_path),
        },
        'language': languages,
        'framework': frameworks,
        'vuln_families': family_rows,
        'likely_sources': summarize_counter(source_counter, 8),
        'likely_sinks': summarize_counter(sink_counter, 8),
        'sanitizer_patterns': summarize_counter(guard_counter, 8),
        'verification_scripts': verification_scripts,
        'fix_patterns': fix_patterns,
        'evidence_priority': evidence_priority,
        'summary': {
            'code_index_items': len(code_index_items),
            'code_path_items': len(code_path_items),
            'family_count': len(family_rows),
            'top_family': family_rows[0]['family'] if family_rows else 'none',
            'payload_context_used': payload_context_path.exists(),
        }
    }

    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_md.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    out_md.write_text(build_markdown(payload), encoding='utf-8')
    print(json.dumps(payload, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
