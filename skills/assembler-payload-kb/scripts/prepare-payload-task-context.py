#!/usr/bin/env python3
from __future__ import annotations

from pathlib import Path
import argparse
import json
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))
from payload_knowledgebase import build_task_context, get_marketplace_runtime, load_catalog, recommend_marketplace_plugins, search_entries, summarize_categories  # noqa: E402

WS = Path(__file__).resolve().parents[1]
REGISTRY = WS / 'memory' / 'runtime' / 'task-registry.json'
GRAPH = WS / 'memory' / 'runtime' / 'task-graph.json'
HISTORY_LOG = WS / 'memory/runtime/plugin-recommendation-history.jsonl'

CATEGORY_HINTS = [
    ('payload-knowledgebase', ['payloader', 'payload', 'knowledgebase', '知识库', 'context', 'catalog']),
    ('auth-security', ['auth', 'oauth', 'oidc', 'saml', 'jwt', 'login', '认证', '授权']),
    ('xss', ['xss', 'cross-site', '跨站']),
    ('file-security', ['upload', 'file', 'zip', '附件', '文件']),
    ('sqli', ['sql', 'sqli', 'nosql', '注入']),
    ('rce', ['rce', 'command', 'deserial', 'cve', 'exec', '漏洞', '利用']),
    ('intranet-security', ['winrm', 'kerberos', 'adcs', 'lateral', '域', '内网']),
    ('tooling', ['tool', 'scan', 'eval', 'benchmark', 'report', 'verify', 'validation', 'analysis', '学习', '技能', '自动化', '评估']),
    ('web-security', ['http', 'websocket', 'ssrf', 'csrf', 'ssti', 'xxe', 'web']),
]

TAG_HINTS = [
    'oauth', 'saml', 'jwt', 'xss', 'upload', 'sql', 'rce', 'websocket', 'ssrf', 'csrf',
    'skill', 'learning', 'benchmark', 'evaluation', 'release', 'kernel', 'report', 'scan'
]

TASK_PROFILES = {
    'auth-review': {
        'categories': ['auth-security'],
        'tags': ['oauth', 'saml', 'jwt'],
        'preferred_kinds': ['skill', 'script', 'learning'],
        'query_terms': ['auth', 'oauth', 'saml', 'oidc', 'login', 'callback', '认证', '授权'],
    },
    'validate-system': {
        'categories': ['tooling'],
        'tags': ['evaluation', 'benchmark'],
        'preferred_kinds': ['script', 'skill', 'learning'],
        'query_terms': ['评估', 'evaluation', 'benchmark', 'validation', 'skill'],
        'recommended_plugins': ['payload-knowledgebase-productization', 'case-backed-security-plugin'],
    },
    'release-gate-nextgen': {
        'categories': ['tooling'],
        'tags': ['release', 'evaluation'],
        'preferred_kinds': ['script', 'skill', 'learning'],
        'query_terms': ['release', 'gate', '评估', 'governed-release'],
        'recommended_plugins': ['payload-knowledgebase-productization', 'case-backed-security-plugin'],
    },
    'kernel-advisor': {
        'categories': ['tooling', 'payload-knowledgebase'],
        'tags': ['kernel', 'skill'],
        'preferred_kinds': ['skill', 'script', 'learning'],
        'query_terms': ['kernel', 'advisor', 'learning', 'skill', '知识库'],
        'recommended_plugins': ['payload-knowledgebase-productization', 'case-backed-security-plugin'],
    },
    'knowledge-distill': {
        'categories': ['payload-knowledgebase', 'tooling'],
        'tags': ['skill', 'learning'],
        'preferred_kinds': ['skill', 'script', 'learning'],
        'query_terms': ['knowledge', 'distill', 'skill', 'learning', '模板'],
        'recommended_plugins': ['payload-knowledgebase-productization'],
    },
    'innovation-proposer': {
        'categories': ['payload-knowledgebase', 'tooling'],
        'tags': ['learning', 'skill'],
        'preferred_kinds': ['skill', 'learning', 'script'],
        'query_terms': ['innovation', 'proposal', 'learning', 'skill'],
        'recommended_plugins': ['payload-knowledgebase-productization', 'case-backed-security-plugin'],
    },
}

STOPWORDS = {
    'bash', 'scripts', 'memory', 'runtime', 'json', 'sh', 'md', 'nextgen', 'task', 'goal', 'plan',
    'the', 'and', 'for', 'with', 'from', 'into', 'true', 'false', 'minutes', 'seconds', 'hours',
    '执行', '生成', '判定', '系统', '任务', '自治', '内核', '核心', '流程', '脚本'
}


def load_task(task_id: str) -> tuple[dict, dict]:
    registry = json.loads(REGISTRY.read_text(encoding='utf-8')) if REGISTRY.exists() else {'tasks': []}
    task = next((item for item in registry.get('tasks', []) if item.get('id') == task_id), None)
    if not task:
        raise SystemExit(f'[ERROR] task not found: {task_id}')
    graph = json.loads(GRAPH.read_text(encoding='utf-8')) if GRAPH.exists() else {'nodes': []}
    node = next((item for item in graph.get('nodes', []) if item.get('id') == task_id), {})
    return task, node


def unique(seq: list[str]) -> list[str]:
    out: list[str] = []
    for item in seq:
        if item and item not in out:
            out.append(item)
    return out


def build_corpus(task: dict, node: dict) -> str:
    parts = [
        task.get('id', ''), task.get('name', ''), task.get('command', ''), task.get('script', ''),
        task.get('change_type', ''), ' '.join(task.get('goal_ids', [])),
        ' '.join(task.get('target_paths', [])), ' '.join(task.get('verification_plan', [])),
        node.get('reason', ''), node.get('policy_state', ''), ' '.join(node.get('goal_ids', [])),
    ]
    return ' '.join(part for part in parts if part)


def infer_categories(corpus: str, task: dict) -> list[str]:
    lowered = corpus.lower()
    hits = []
    profile = TASK_PROFILES.get(task.get('id', ''), {})
    hits.extend(profile.get('categories', []))
    for category, keywords in CATEGORY_HINTS:
        if any(keyword.lower() in lowered for keyword in keywords):
            hits.append(category)
    if not hits:
        hits.append('tooling')
    if 'knowledge' in lowered or 'learning' in lowered or 'skill' in lowered:
        hits.append('payload-knowledgebase')
    if any(word in lowered for word in ['auth', 'oauth', 'oidc', 'saml', 'login', '认证', '授权', 'callback', 'relaystate', 'redirect_uri']):
        hits.insert(0, 'auth-security')
    return unique(hits[:4])


def infer_tags(corpus: str, task: dict) -> list[str]:
    lowered = corpus.lower()
    profile = TASK_PROFILES.get(task.get('id', ''), {})
    hits = list(profile.get('tags', []))
    hits.extend([tag for tag in TAG_HINTS if tag in lowered])
    if 'oauth' in lowered or 'saml' in lowered or 'jwt' in lowered:
        hits.append('auth-security')
    return unique(hits[:8])


def infer_query(corpus: str, categories: list[str], tags: list[str], task: dict) -> str:
    words = re.findall(r'[a-zA-Z0-9_\-]{3,}|[\u4e00-\u9fff]{2,}', corpus.lower())
    query_terms: list[str] = []
    profile = TASK_PROFILES.get(task.get('id', ''), {})
    query_terms.extend(profile.get('query_terms', []))
    for word in words:
        word = word.strip('-_')
        if not word or word in STOPWORDS:
            continue
        if word in query_terms:
            continue
        if any(ch.isdigit() for ch in word) and len(word) <= 3:
            continue
        query_terms.append(word)
    query_terms = categories + tags + query_terms
    return ' '.join(unique(query_terms)[:12])


def infer_kinds(task: dict) -> list[str]:
    profile = TASK_PROFILES.get(task.get('id', ''), {})
    if profile.get('preferred_kinds'):
        return list(profile['preferred_kinds'])
    change_type = (task.get('change_type') or '').lower()
    goal_ids = ' '.join(task.get('goal_ids', [])).lower()
    if change_type in {'knowledge'} or 'learning' in goal_ids:
        return ['skill', 'learning', 'script']
    if change_type in {'verification', 'release', 'execution'}:
        return ['script', 'skill', 'learning']
    return ['skill', 'script', 'learning']


def merge_ranked(result_sets: list[list[dict]], limit: int) -> list[dict]:
    merged: list[dict] = []
    seen: set[str] = set()
    for result_set in result_sets:
        for item in result_set:
            key = item.get('id', '')
            if key in seen:
                continue
            seen.add(key)
            merged.append(item)
            if len(merged) >= limit:
                return merged
    return merged




def rerank_for_task(results: list[dict], task: dict) -> list[dict]:
    task_name = (task.get('name') or '').strip().lower()
    task_script = (task.get('script') or '').strip().lower()
    task_command = (task.get('command') or '').strip().lower()
    task_goals = [item.lower() for item in task.get('goal_ids', [])]
    task_targets = [item.lower() for item in task.get('target_paths', [])]

    def boost(item: dict) -> tuple[int, str]:
        score = int(item.get('_score', 0))
        reasons = []
        title = (item.get('title') or '').strip().lower()
        related = ' '.join(item.get('related_files', [])).lower()
        commands = ' '.join(item.get('commands', [])).lower()
        refs = ' '.join(item.get('references', [])).lower()
        source_file = (item.get('source', {}) or {}).get('file', '').lower()

        if task_name and title == task_name:
            score += 120
            reasons.append('exact-task-title')
        elif task_name and task_name in title:
            score += 60
            reasons.append('task-title-match')

        if task_script and (task_script == source_file or task_script in related or Path(task_script).name in commands):
            score += 100
            reasons.append('task-script-match')

        if task_command and task_command in commands:
            score += 80
            reasons.append('task-command-match')

        if task_goals and any(f'goal:{goal}' in refs for goal in task_goals):
            score += 35
            reasons.append('goal-match')

        if task_targets and any(target in related for target in task_targets):
            score += 35
            reasons.append('target-path-match')

        return score, ','.join(reasons)

    ranked = []
    for item in results:
        boosted_score, boosted_reason = boost(item)
        row = dict(item)
        row['_score'] = boosted_score
        if boosted_reason:
            row.setdefault('_reasons', []).insert(0, f'任务相关性加权:{boosted_reason}')
        ranked.append(row)

    ranked.sort(key=lambda item: (-item.get('_score', 0), item.get('title', '').lower()))
    return ranked

def select_results(catalog: dict, task: dict, node: dict, limit: int, dedupe_title: bool) -> tuple[list[dict], dict]:
    corpus = build_corpus(task, node)
    categories = infer_categories(corpus, task)
    tags = infer_tags(corpus, task)
    query = infer_query(corpus, categories, tags, task)
    preferred_kinds = infer_kinds(task)

    category_results = search_entries(
        catalog,
        query=query,
        categories=categories,
        kinds=[],
        tags=tags,
        limit=max(limit * 3, 12),
        dedupe_title=dedupe_title,
        kind_priority=preferred_kinds,
    )

    per_kind_sets = []
    for kind in preferred_kinds:
        per_kind_sets.append(search_entries(
            catalog,
            query=query,
            categories=categories,
            kinds=[kind],
            tags=tags,
            limit=max(limit, 4),
            dedupe_title=dedupe_title,
            kind_priority=preferred_kinds,
        ))

    fallback_sets = [
        search_entries(
            catalog,
            query='',
            categories=categories,
            kinds=['skill', 'script'],
            tags=[],
            limit=max(limit, 4),
            dedupe_title=dedupe_title,
            kind_priority=preferred_kinds,
        ),
        search_entries(
            catalog,
            query=query,
            categories=[],
            kinds=['skill', 'script'],
            tags=tags,
            limit=max(limit, 4),
            dedupe_title=dedupe_title,
            kind_priority=preferred_kinds,
        ),
        search_entries(
            catalog,
            query=query,
            categories=[],
            kinds=['learning'],
            tags=tags,
            limit=max(limit, 4),
            dedupe_title=dedupe_title,
            kind_priority=preferred_kinds,
        ),
    ]

    results = merge_ranked(per_kind_sets + [category_results] + fallback_sets, limit)
    results = rerank_for_task(results, task)[:limit]
    kind_counts = {}
    for item in results:
        kind = item.get('kind', 'unknown')
        kind_counts[kind] = kind_counts.get(kind, 0) + 1
    gaps = []
    if not kind_counts.get('skill', 0):
        gaps.append('no-skill-match')
    if not kind_counts.get('script', 0):
        gaps.append('no-script-match')
    if len(results) < min(limit, 4):
        gaps.append('low-result-count')
    metadata = {
        'query': query,
        'categories': categories,
        'kinds': preferred_kinds,
        'preferred_kinds': preferred_kinds,
        'tags': tags,
        'corpus': corpus,
        'selection_strategy': 'kind-first blended search',
        'result_kind_counts': kind_counts,
        'selection_gaps': gaps,
    }
    return results, metadata




def plugin_recommendations_for_task(catalog: dict, task: dict, results: list[dict]) -> list[dict]:
    recommendations = recommend_marketplace_plugins(results)
    if recommendations:
        return recommendations

    profile = TASK_PROFILES.get(task.get('id', ''), {})
    preferred = profile.get('recommended_plugins', [])
    if not preferred:
        return []

    selected = []
    seen = set()
    for plugin_name in preferred:
        for item in catalog.get('entries', []):
            source = item.get('source', {}) or {}
            install = item.get('install_suggestion', {}) or {}
            candidates = {
                source.get('package_name', ''),
                install.get('plugin_name', ''),
                item.get('title', ''),
            }
            if plugin_name not in candidates:
                continue
            key = install.get('plugin_name') or source.get('package_name') or item.get('title', '')
            if key in seen:
                continue
            plugin_key = install.get('plugin_name') or source.get('package_name') or item.get('title', '')
            rec = {
                'plugin_name': plugin_key,
                'marketplace': install.get('marketplace', ''),
                'source_dir': install.get('source_dir', ''),
                'plugin_manifest': install.get('plugin_manifest', ''),
                'recommended_mode': install.get('recommended_mode', ''),
                'install_hint': install.get('install_hint', ''),
                'runtime': get_marketplace_runtime(plugin_key),
                'evidence_titles': [item.get('title', '')],
                'explicit_keywords': (item.get('trigger_suggestion', {}) or {}).get('explicit_keywords', [])[:10],
                'implicit_intents': (item.get('trigger_suggestion', {}) or {}).get('implicit_intents', [])[:10],
                'best_score': int(item.get('_score', 0) or 0),
                'recommended_by': [source.get('type', 'task-profile')],
            }
            selected.append(rec)
            seen.add(key)
            break
    return selected



def append_plugin_recommendation_history(task: dict, node: dict, metadata: dict, recommendations: list[dict]) -> None:
    if not recommendations:
        return
    import datetime as dt
    entry = {
        'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'task_id': task.get('id', ''),
        'task_name': task.get('name', ''),
        'change_type': task.get('change_type', ''),
        'categories': metadata.get('categories', []),
        'tags': metadata.get('tags', []),
        'selection_query': metadata.get('query', ''),
        'task_graph_status': node.get('status', ''),
        'recommended_plugins': recommendations,
    }
    HISTORY_LOG.parent.mkdir(parents=True, exist_ok=True)
    with HISTORY_LOG.open('a', encoding='utf-8') as fh:
        fh.write(json.dumps(entry, ensure_ascii=False) + '\n')

def markdown_for_task(task: dict, node: dict, results: list[dict], metadata: dict, marketplace_recommendations: list[dict]) -> str:
    intro = [
        '# Auto Payload Context',
        '',
        f'- Task ID: {task.get("id", "")}',
        f'- Task Name: {task.get("name", task.get("id", ""))}',
        f'- Command: {task.get("command", "")}',
        f'- Change Type: {task.get("change_type", "task")}',
        f'- Query: {metadata.get("query", "")}',
        f'- Categories: {", ".join(metadata.get("categories", [])) or "n/a"}',
        f'- Kinds: {", ".join(metadata.get("kinds", [])) or "n/a"}',
        f'- Preferred Kinds: {", ".join(metadata.get("preferred_kinds", [])) or "n/a"}',
        f'- Tags: {", ".join(metadata.get("tags", [])) or "n/a"}',
        f'- Selection Strategy: {metadata.get("selection_strategy", "n/a")}',
        f'- Result Kinds: {metadata.get("result_kind_counts", {}) or "n/a"}',
        f'- Selection Gaps: {metadata.get("selection_gaps", []) or "n/a"}',
        f'- Result Count: {len(results)}',
    ]
    if node:
        intro.append(f'- Task Graph Status: {node.get("status", "") or "n/a"}')
        intro.append(f'- Task Graph Reason: {node.get("reason", "") or "n/a"}')
    intro.append('')
    return '\n'.join(intro) + build_task_context(task.get('name') or task.get('id') or metadata.get('query', ''), results, categories=metadata.get('categories', []), tags=metadata.get('tags', []), marketplace_recommendations=marketplace_recommendations)


def main() -> int:
    parser = argparse.ArgumentParser(description='Prepare task-specific payload context for agent execution.')
    parser.add_argument('--task-id', required=True, help='Task id from task-registry.json')
    parser.add_argument('--catalog', default='', help='Optional catalog path override')
    parser.add_argument('--limit', type=int, default=6, help='Max entries')
    parser.add_argument('--dedupe-title', action='store_true', default=True, help='Keep best entry per title+kind')
    parser.add_argument('--save-md', default='', help='Write markdown context to this path')
    parser.add_argument('--save-json', default='', help='Write JSON context to this path')
    parser.add_argument('--latest', action='store_true', help='Also refresh latest payload context snapshot')
    args = parser.parse_args()

    task, node = load_task(args.task_id)
    catalog = load_catalog(args.catalog or None)
    results, metadata = select_results(catalog, task, node, args.limit, args.dedupe_title)

    marketplace_recommendations = plugin_recommendations_for_task(catalog, task, results)
    append_plugin_recommendation_history(task, node, metadata, marketplace_recommendations)
    markdown = markdown_for_task(task, node, results, metadata, marketplace_recommendations=marketplace_recommendations)
    payload = {
        'task': task,
        'task_graph_node': node,
        'selection': metadata,
        'category_distribution': summarize_categories(results),
        'marketplace_recommendations': marketplace_recommendations,
        'results': results,
    }

    if args.save_md:
        md_path = Path(args.save_md)
        if not md_path.is_absolute():
            md_path = WS / md_path
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(markdown, encoding='utf-8')
        print(f'[OK] wrote {md_path}')
    else:
        print(markdown)

    if args.save_json:
        json_path = Path(args.save_json)
        if not json_path.is_absolute():
            json_path = WS / json_path
        json_path.parent.mkdir(parents=True, exist_ok=True)
        json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        print(f'[OK] wrote {json_path}')

    if args.latest:
        latest_md = WS / 'memory/runtime/payload-task-context-latest.md'
        latest_json = WS / 'memory/runtime/payload-task-context-latest.json'
        latest_md.write_text(markdown, encoding='utf-8')
        latest_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        print(f'[OK] wrote {latest_md}')
        print(f'[OK] wrote {latest_json}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
