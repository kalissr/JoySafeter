from __future__ import annotations

from pathlib import Path
import json
import re
from collections import Counter
from typing import Iterable

WS = Path(__file__).resolve().parents[2]
CATALOG_PATH = WS / 'tools' / 'payload-knowledgebase' / 'catalog.v1.json'
MARKETPLACE_PATH = WS / '.claude-plugin' / 'marketplace.json'


def load_catalog(path: str | Path | None = None) -> dict:
    target = Path(path) if path else CATALOG_PATH
    return json.loads(target.read_text(encoding='utf-8'))


def normalize(value: object) -> str:
    return re.sub(r'\s+', ' ', str(value or '').strip().lower())


def split_query(text: str) -> list[str]:
    return [part for part in re.split(r'[\s,，;；/|]+', normalize(text)) if part]


def entry_blobs(entry: dict) -> dict[str, str]:
    return {
        'title': normalize(entry.get('title')),
        'category': normalize(entry.get('top_level_category')),
        'label': normalize(entry.get('top_level_label')),
        'tags': normalize(' '.join(entry.get('tags', []))),
        'summary': normalize(entry.get('summary')),
        'principle': normalize(entry.get('principle')),
        'steps': normalize(' '.join(entry.get('steps', []))),
        'commands': normalize(' '.join(entry.get('commands', []))),
        'variables': normalize(' '.join(entry.get('variables', []))),
        'references': normalize(' '.join(entry.get('references', []))),
        'related_files': normalize(' '.join(entry.get('related_files', []))),
    }


def _matches_all(required: Iterable[str], blob: str) -> bool:
    required = [normalize(item) for item in required if normalize(item)]
    if not required:
        return True
    return all(item in blob for item in required)


def score_entry(
    entry: dict,
    query: str = '',
    categories: Iterable[str] | None = None,
    kinds: Iterable[str] | None = None,
    tags: Iterable[str] | None = None,
) -> tuple[int, list[str]] | None:
    categories = [normalize(item) for item in (categories or []) if normalize(item)]
    kinds = [normalize(item) for item in (kinds or []) if normalize(item)]
    tags = [normalize(item) for item in (tags or []) if normalize(item)]

    entry_kind = normalize(entry.get('kind'))
    entry_category = normalize(entry.get('top_level_category'))
    entry_tags = [normalize(item) for item in entry.get('tags', [])]

    if kinds and entry_kind not in kinds:
        return None
    if categories and entry_category not in categories:
        return None
    if tags and not all(tag in entry_tags or tag == entry_category for tag in tags):
        return None

    blobs = entry_blobs(entry)
    score = 0
    reasons: list[str] = []

    if kinds:
        score += 4
        reasons.append(f'类型过滤命中:{entry_kind}')
    if categories:
        score += 10
        reasons.append(f'分类过滤命中:{entry_category}')
    if tags:
        score += 6 * len(tags)
        reasons.append('标签过滤命中:' + ', '.join(tags))

    norm_query = normalize(query)
    terms = split_query(query)
    if norm_query:
        combined = ' '.join(blobs.values())
        if norm_query in blobs['title']:
            score += 40
            reasons.append(f'标题短语命中:{query}')
        elif norm_query in combined:
            score += 22
            reasons.append(f'全文短语命中:{query}')

        for term in terms:
            if term in blobs['title']:
                score += 16
                reasons.append(f'标题命中:{term}')
            elif term in blobs['category'] or term in blobs['label'] or term in blobs['tags']:
                score += 12
                reasons.append(f'分类/标签命中:{term}')
            elif term in blobs['summary']:
                score += 8
                reasons.append(f'摘要命中:{term}')
            elif term in blobs['principle']:
                score += 6
                reasons.append(f'检查项命中:{term}')
            elif term in blobs['steps']:
                score += 5
                reasons.append(f'步骤命中:{term}')
            elif term in blobs['commands'] or term in blobs['variables'] or term in blobs['references']:
                score += 4
                reasons.append(f'命令/变量/引用命中:{term}')

        if score == 0:
            return None

    return score, reasons[:8]


def search_entries(
    catalog: dict,
    query: str = '',
    categories: Iterable[str] | None = None,
    kinds: Iterable[str] | None = None,
    tags: Iterable[str] | None = None,
    limit: int = 10,
    dedupe_title: bool = False,
    kind_priority: Iterable[str] | None = None,
) -> list[dict]:
    results: list[dict] = []
    for entry in catalog.get('entries', []):
        scored = score_entry(entry, query=query, categories=categories, kinds=kinds, tags=tags)
        if not scored:
            continue
        score, reasons = scored
        item = dict(entry)
        item['_score'] = score
        item['_reasons'] = reasons
        results.append(item)

    priority_order = [normalize(item) for item in (kind_priority or []) if normalize(item)]
    priority_rank = {kind: idx for idx, kind in enumerate(priority_order)}
    def kind_rank(item: dict) -> int:
        return priority_rank.get(normalize(item.get('kind')), len(priority_rank) + 1)

    results.sort(key=lambda item: (-item['_score'], kind_rank(item), item.get('title', '').lower()))

    if dedupe_title:
        deduped: list[dict] = []
        seen: set[tuple[str, str]] = set()
        for item in results:
            key = (normalize(item.get('title')), normalize(item.get('kind')))
            if key in seen:
                continue
            seen.add(key)
            deduped.append(item)
        results = deduped

    return results[: max(limit, 1)]


def summarize_categories(entries: Iterable[dict]) -> dict[str, int]:
    counter = Counter(entry.get('top_level_category', 'general') for entry in entries)
    return dict(sorted(counter.items(), key=lambda item: (-item[1], item[0])))




def recommend_marketplace_plugins(results: Iterable[dict]) -> list[dict]:
    recommendations = {}

    for item in results:
        install = item.get('install_suggestion', {}) or {}
        plugin_name = (install.get('plugin_name') or '').strip()
        if not plugin_name:
            continue

        entry = recommendations.setdefault(plugin_name, {
            'plugin_name': plugin_name,
            'marketplace': install.get('marketplace', ''),
            'source_dir': install.get('source_dir', ''),
            'plugin_manifest': install.get('plugin_manifest', ''),
            'recommended_mode': install.get('recommended_mode', ''),
            'install_hint': install.get('install_hint', ''),
            'runtime': get_marketplace_runtime(plugin_name),
            'evidence_titles': [],
            'explicit_keywords': [],
            'implicit_intents': [],
            'best_score': 0,
            'recommended_by': set(),
        })

        score = int(item.get('_score', 0) or 0)
        if score > entry['best_score']:
            entry['best_score'] = score
        title = item.get('title', '').strip()
        if title and title not in entry['evidence_titles']:
            entry['evidence_titles'].append(title)

        source_type = (item.get('source', {}) or {}).get('type', '')
        if source_type:
            entry['recommended_by'].add(source_type)

        trigger = item.get('trigger_suggestion', {}) or {}
        for keyword in trigger.get('explicit_keywords', [])[:10]:
            if keyword not in entry['explicit_keywords']:
                entry['explicit_keywords'].append(keyword)
        for intent in trigger.get('implicit_intents', [])[:10]:
            if intent not in entry['implicit_intents']:
                entry['implicit_intents'].append(intent)

    rows = []
    for row in recommendations.values():
        row['recommended_by'] = sorted(row['recommended_by'])
        rows.append(row)
    rows.sort(key=lambda row: (-row['best_score'], row['plugin_name']))
    return rows


def render_marketplace_recommendations(recommendations: list[dict]) -> list[str]:
    if not recommendations:
        return []
    lines = ['## Marketplace Recommendations', '']
    for idx, rec in enumerate(recommendations, 1):
        runtime = rec.get('runtime', {}) or {}
        title = '推荐激活'
        if runtime.get('activated'):
            title = '已激活并优先维护'
        lines.append(f'{idx}. {title} `{rec["plugin_name"]}`')
        if runtime.get('activated'):
            lines.append(f'激活时间: {runtime.get("activated_at", runtime.get("recommended_at", "n/a"))}')
            lines.append(f'维护优先级: {runtime.get("maintenance_priority", runtime.get("activation_priority", "n/a"))}')
        elif rec.get('install_hint'):
            lines.append(f'安装建议: {rec["install_hint"]}')
        if rec.get('recommended_mode'):
            lines.append(f'推荐方式: {rec["recommended_mode"]}')
        if rec.get('evidence_titles'):
            lines.append(f'命中依据: {", ".join(rec["evidence_titles"][:3])}')
        if rec.get('explicit_keywords'):
            lines.append(f'显式触发: {", ".join(rec["explicit_keywords"][:6])}')
        if rec.get('implicit_intents'):
            lines.append(f'隐含触发: {", ".join(rec["implicit_intents"][:4])}')
        lines.append('')
    return lines



def get_marketplace_runtime(plugin_name: str) -> dict:
    if not plugin_name or not MARKETPLACE_PATH.exists():
        return {}
    try:
        data = json.loads(MARKETPLACE_PATH.read_text(encoding='utf-8'))
    except Exception:
        return {}
    for plugin in data.get('plugins', []):
        if plugin.get('name') == plugin_name:
            runtime = plugin.get('runtime', {})
            return runtime if isinstance(runtime, dict) else {}
    return {}


def plugin_runtime_label(install: dict) -> str:
    plugin_name = (install or {}).get('plugin_name', '')
    runtime = get_marketplace_runtime(plugin_name)
    if runtime.get('activated'):
        priority = runtime.get('maintenance_priority') or runtime.get('activation_priority') or ''
        return f'已激活 / 维护优先级={priority}' if priority else '已激活'
    if runtime.get('recommended'):
        return '已推荐未激活'
    return '未激活'

def render_query_markdown(results: list[dict], query: str = '') -> str:
    lines = ['# Payload Knowledgebase Query', '']
    if query:
        lines.append(f'- Query: {query}')
    lines.append(f'- Result count: {len(results)}')
    lines.append('')
    lines.extend(render_marketplace_recommendations(recommend_marketplace_plugins(results)))
    for idx, item in enumerate(results, 1):
        lines.append(f'## {idx}. {item["title"]}')
        lines.append(f'- kind: {item.get("kind", "") }')
        lines.append(f'- category: {item.get("top_level_category", "") }')
        lines.append(f'- score: {item.get("_score", 0)}')
        lines.append(f'- why: {"; ".join(item.get("_reasons", [])) or "n/a"}')
        if item.get('summary'):
            lines.append(f'- summary: {item["summary"]}')
        if item.get('variables'):
            lines.append(f'- variables: {", ".join(item["variables"][:8])}')
        if item.get('install_suggestion', {}).get('install_hint'):
            lines.append(f'- install: {item["install_suggestion"]["install_hint"]}')
            lines.append(f'- activation: {plugin_runtime_label(item.get("install_suggestion", {}))}')
        explicit = item.get('trigger_suggestion', {}).get('explicit_keywords', [])
        implicit = item.get('trigger_suggestion', {}).get('implicit_intents', [])
        if explicit:
            lines.append(f'- triggers: {", ".join(explicit[:6])}')
        if implicit:
            lines.append(f'- implicit: {", ".join(implicit[:4])}')
        if item.get('related_files'):
            lines.append(f'- files: {", ".join(item["related_files"][:4])}')
        lines.append('')
    return '\n'.join(lines).rstrip() + '\n'


def build_task_context(task: str, results: list[dict], categories: Iterable[str] | None = None, tags: Iterable[str] | None = None, marketplace_recommendations: list[dict] | None = None) -> str:
    cat_summary = summarize_categories(results)
    lines = [
        '# Payload Task Context',
        '',
        f'- Task: {task}',
        f'- Selected entries: {len(results)}',
    ]
    if categories:
        lines.append(f'- Categories: {", ".join(categories)}')
    if tags:
        lines.append(f'- Tags: {", ".join(tags)}')
    if cat_summary:
        lines.append('- Category distribution: ' + ', '.join(f'{key}={value}' for key, value in cat_summary.items()))
    lines.append('')

    recommendations = marketplace_recommendations if marketplace_recommendations is not None else recommend_marketplace_plugins(results)
    lines.extend(render_marketplace_recommendations(recommendations))

    scripts = [item for item in results if item.get('kind') == 'script']
    skills = [item for item in results if item.get('kind') == 'skill']
    learnings = [item for item in results if item.get('kind') == 'learning']

    lines.extend(['## Recommended Execution Order', ''])
    recommendations = []
    if skills:
        recommendations.append('先阅读正式技能，明确适用边界、检查清单和最小验证路径。')
    if scripts:
        recommendations.append('再选择可执行脚本骨架，把目标参数和变量占位符补齐。')
    if learnings:
        recommendations.append('最后回看学习条目，补充背景、案例和绕过细节。')
    if not recommendations:
        recommendations.append('当前未找到足够条目，请放宽筛选条件或补充 catalog。')
    for idx, item in enumerate(recommendations, 1):
        lines.append(f'{idx}. {item}')
    lines.append('')

    for idx, item in enumerate(results, 1):
        lines.append(f'## Entry {idx}: {item["title"]}')
        lines.append(f'- Kind: {item.get("kind", "") }')
        lines.append(f'- Category: {item.get("top_level_category", "") } / {item.get("top_level_label", "") }')
        lines.append(f'- Why relevant: {"; ".join(item.get("_reasons", [])) or "n/a"}')
        if item.get('summary'):
            lines.append(f'- Summary: {item["summary"]}')
        if item.get('principle'):
            lines.append(f'- Principle: {item["principle"]}')
        if item.get('steps'):
            lines.append('- Key steps:')
            for step in item['steps'][:5]:
                lines.append(f'  - {step}')
        if item.get('commands'):
            lines.append(f'- Commands: {", ".join(item["commands"][:8])}')
        if item.get('variables'):
            lines.append(f'- Variables: {", ".join(item["variables"][:8])}')
        if item.get('install_suggestion', {}).get('install_hint'):
            lines.append(f'- Install: {item["install_suggestion"]["install_hint"]}')
            lines.append(f'- Activation: {plugin_runtime_label(item.get("install_suggestion", {}))}')
        explicit = item.get('trigger_suggestion', {}).get('explicit_keywords', [])
        implicit = item.get('trigger_suggestion', {}).get('implicit_intents', [])
        if explicit:
            lines.append(f'- Explicit triggers: {", ".join(explicit[:8])}')
        if implicit:
            lines.append(f'- Implicit triggers: {", ".join(implicit[:6])}')
        if item.get('references'):
            lines.append(f'- References: {", ".join(item["references"][:5])}')
        if item.get('related_files'):
            lines.append(f'- Related files: {", ".join(item["related_files"][:6])}')
        lines.append('')

    lines.extend([
        '## Agent Notes',
        '',
        '- 优先使用 `kind=skill` 条目定边界，避免直接把学习摘要当作执行命令。',
        '- 遇到 `kind=script` 条目时，先确认输入变量，再决定是否进入真实执行。',
        '- 如果同名 learning 条目很多，说明该主题近期被重复学习，可优先做去重整理或升级到正式技能。',''
    ])
    return '\n'.join(lines).rstrip() + '\n'
