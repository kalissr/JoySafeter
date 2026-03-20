#!/usr/bin/env python3
from __future__ import annotations

from pathlib import Path
import argparse
import json
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))
from payload_knowledgebase import build_task_context, load_catalog, recommend_marketplace_plugins, search_entries  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description='Generate agent-ready task context from payload knowledgebase.')
    parser.add_argument('--task', required=True, help='Task description for the agent')
    parser.add_argument('--category', action='append', default=[], help='Top level category filter')
    parser.add_argument('--kind', action='append', default=[], help='Entry kind filter: learning/skill/script')
    parser.add_argument('--tag', action='append', default=[], help='Tag filter')
    parser.add_argument('--limit', type=int, default=8, help='Max entries to include')
    parser.add_argument('--dedupe-title', action='store_true', help='Keep only best match per title+kind')
    parser.add_argument('--catalog', default='', help='Optional catalog path override')
    parser.add_argument('--save', default='', help='Optional output path')
    parser.add_argument('--latest', action='store_true', help='Save to memory/runtime/payload-task-context-latest.md')
    parser.add_argument('--output', choices=['markdown', 'json'], default='markdown')
    args = parser.parse_args()

    catalog = load_catalog(args.catalog or None)
    results = search_entries(
        catalog,
        query=args.task,
        categories=args.category,
        kinds=args.kind,
        tags=args.tag,
        limit=args.limit,
        dedupe_title=args.dedupe_title,
    )

    recommendations = recommend_marketplace_plugins(results)

    if args.output == 'json':
        payload = {
            'task': args.task,
            'filters': {
                'category': args.category,
                'kind': args.kind,
                'tag': args.tag,
                'limit': args.limit,
                'dedupe_title': args.dedupe_title,
            },
            'marketplace_recommendations': recommendations,
            'results': results,
        }
        content = json.dumps(payload, ensure_ascii=False, indent=2) + '\n'
    else:
        content = build_task_context(args.task, results, categories=args.category, tags=args.tag, marketplace_recommendations=recommendations)

    save_path = ''
    if args.latest:
        save_path = 'memory/runtime/payload-task-context-latest.md'
    elif args.save:
        save_path = args.save

    if save_path:
        target = Path(save_path)
        if not target.is_absolute():
            target = Path(__file__).resolve().parents[1] / target
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding='utf-8')
        print(f'[OK] wrote {target}')
    else:
        print(content)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
