#!/usr/bin/env python3
from __future__ import annotations

from pathlib import Path
import argparse
import json
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))
from payload_knowledgebase import load_catalog, render_query_markdown, search_entries  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description='Query payload knowledgebase catalog for agent use.')
    parser.add_argument('--query', default='', help='Search text, e.g. "oauth auth bypass"')
    parser.add_argument('--category', action='append', default=[], help='Top level category filter')
    parser.add_argument('--kind', action='append', default=[], help='Entry kind filter: learning/skill/script')
    parser.add_argument('--tag', action='append', default=[], help='Tag filter')
    parser.add_argument('--limit', type=int, default=10, help='Max results')
    parser.add_argument('--dedupe-title', action='store_true', help='Keep only best match per title+kind')
    parser.add_argument('--catalog', default='', help='Optional catalog path override')
    parser.add_argument('--output', choices=['markdown', 'json', 'ids'], default='markdown')
    args = parser.parse_args()

    if not args.query and not args.category and not args.kind and not args.tag:
        parser.error('at least one of --query/--category/--kind/--tag is required')

    catalog = load_catalog(args.catalog or None)
    results = search_entries(
        catalog,
        query=args.query,
        categories=args.category,
        kinds=args.kind,
        tags=args.tag,
        limit=args.limit,
        dedupe_title=args.dedupe_title,
    )

    if args.output == 'json':
        print(json.dumps(results, ensure_ascii=False, indent=2))
    elif args.output == 'ids':
        for item in results:
            print(item['id'])
    else:
        print(render_query_markdown(results, query=args.query))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
