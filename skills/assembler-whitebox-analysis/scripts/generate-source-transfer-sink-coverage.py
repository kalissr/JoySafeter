#!/usr/bin/env python3
from __future__ import annotations

from collections import defaultdict
from pathlib import Path
import argparse
import datetime as dt
import json
import re

WS = Path(__file__).resolve().parents[1]
RUNTIME = WS / 'memory' / 'runtime'
DEFAULT_ATTACK_PATHS = RUNTIME / 'attack-paths.json'
DEFAULT_VULN_MAP = RUNTIME / 'vuln-family-map.json'
DEFAULT_AUDIT_CONTEXT = RUNTIME / 'audit-task-context-latest.json'
DEFAULT_OUT_JSON = RUNTIME / 'source-transfer-sink-coverage-latest.json'
DEFAULT_OUT_MD = RUNTIME / 'source-transfer-sink-coverage-latest.md'

DOMAIN_TO_FAMILY = {
    'authz': ['authorization_bypass', 'authentication_bypass', 'idor'],
    'xss': ['xss'],
    'ssrf': ['ssrf'],
    'file': ['path_traversal', 'idor'],
    'injection': ['command_injection', 'sql_injection', 'xxe', 'insecure_deserialization'],
    'logic': ['authentication_bypass', 'authorization_bypass', 'hardcoded_secret', 'weak_crypto'],
}
SEVERITY_ORDER = {'critical': 4, 'high': 3, 'medium': 2, 'low': 1, 'info': 0, 'unknown': 0}
NOISY_PATH_HINTS = ('memory/js-mining/', 'chunk-vendors', '/beautified/', 'memory/foxcode-analysis/')
HIGH_SIGNAL_PATH_HINTS = ('scripts/', 'autoresearch/', 'tools/', 'agents/')


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description='Generate batch source-transfer-sink coverage cards from attack paths.')
    parser.add_argument('--attack-paths', default=str(DEFAULT_ATTACK_PATHS))
    parser.add_argument('--vuln-map', default=str(DEFAULT_VULN_MAP))
    parser.add_argument('--audit-context', default=str(DEFAULT_AUDIT_CONTEXT))
    parser.add_argument('--out-json', default=str(DEFAULT_OUT_JSON))
    parser.add_argument('--out-md', default=str(DEFAULT_OUT_MD))
    parser.add_argument('--per-family-limit', type=int, default=4)
    parser.add_argument('--max-cards', type=int, default=32)
    return parser.parse_args()


def load_json(path: Path, default):
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding='utf-8'))


def family_score(item: dict, family_def: dict) -> int:
    score = 0
    if item.get('domain') in set(family_def.get('match_domains', [])):
        score += 5
    if (item.get('source') or {}).get('type') in set(family_def.get('source_types', [])):
        score += 2
    if (item.get('sink') or {}).get('type') in set(family_def.get('sink_types', [])):
        score += 4
    guard_types = set(item.get('guard_type', []) or [])
    if guard_types.intersection(set(family_def.get('sanitizer_guards', []))):
        score += 1
    return score


def infer_family(item: dict, families: dict) -> tuple[str, dict]:
    ranked = []
    candidates = DOMAIN_TO_FAMILY.get(item.get('domain', ''), [])
    for family in candidates:
        family_def = families.get(family, {})
        ranked.append((family_score(item, family_def), family, family_def))
    for family, family_def in families.items():
        if family not in candidates:
            score = family_score(item, family_def)
            if score > 0:
                ranked.append((score, family, family_def))
    ranked.sort(key=lambda row: (-row[0], row[1]))
    if ranked and ranked[0][0] > 0:
        _, family, family_def = ranked[0]
        return family, family_def
    return 'unknown', {}


def route_reachability_score(item: dict) -> float:
    score = 0.0
    if item.get('target_route'):
        score += 0.45
    if item.get('target_method'):
        score += 0.20
    runtime_target = item.get('runtime_target', '')
    if runtime_target and '127.0.0.1' not in runtime_target:
        score += 0.20
    elif runtime_target:
        score += 0.10
    source_path = item.get('source_path', '')
    if source_path.startswith(HIGH_SIGNAL_PATH_HINTS):
        score += 0.15
    if any(hint in source_path for hint in NOISY_PATH_HINTS):
        score -= 0.25
    return max(0.0, min(score, 1.0))


def guard_quality_score(item: dict) -> float:
    guard_present = item.get('guard_present', False)
    guard_types = set(item.get('guard_type', []) or [])
    score = 0.75 if not guard_present else 0.25
    if not guard_present:
        score += 0.15
    if 'ownership_guard' in guard_types or 'auth_guard' in guard_types:
        score -= 0.10
    if 'sanitize_guard' in guard_types:
        score -= 0.05
    return max(0.0, min(score, 1.0))


def exploit_clarity_score(item: dict, family_def: dict) -> float:
    hypothesis = item.get('exploit_hypothesis', '') or ''
    report_rule = family_def.get('report_rule', '') or ''
    source = item.get('source') or {}
    sink = item.get('sink') or {}
    score = 0.0
    if len(hypothesis) >= 18:
        score += 0.35
    if source.get('type'):
        score += 0.15
    if sink.get('type'):
        score += 0.15
    if family_def.get('verification_scripts'):
        score += 0.15
    if report_rule:
        score += 0.10
    if (source.get('snippet') and len(source.get('snippet', '')) > 12) or (sink.get('snippet') and len(sink.get('snippet', '')) > 12):
        score += 0.10
    return max(0.0, min(score, 1.0))


def build_card(item: dict, family: str, family_def: dict) -> dict:
    guard_present = item.get('guard_present', False)
    candidate_scope = 'same-file' if item.get('source_path') == item.get('sink_path') else 'cross-file'
    reachability = route_reachability_score(item)
    guard_quality = guard_quality_score(item)
    exploit_clarity = exploit_clarity_score(item, family_def)
    ranking_score = round(
        reachability * 0.35 +
        guard_quality * 0.35 +
        exploit_clarity * 0.30,
        4,
    )
    path = item.get('target_route', '') or item.get('source_path', '')
    noise_flags = []
    if any(hint in path for hint in NOISY_PATH_HINTS):
        noise_flags.append('generated_or_mined_js')
    if not item.get('target_route'):
        noise_flags.append('no_explicit_route')
    if item.get('guard_present'):
        noise_flags.append('guard_present')
    return {
        'candidate_id': item.get('candidate_id', ''),
        'family': family,
        'severity': family_def.get('severity', 'unknown'),
        'status': 'SUSPECTED' if not guard_present else 'INFO',
        'path': path,
        'method': item.get('target_method', ''),
        'source_path': item.get('source_path', ''),
        'sink_path': item.get('sink_path', ''),
        'source': item.get('source', {}),
        'transfer': {
            'summary': '静态 attack path 批量生成的覆盖卡片，需后续结合真实入口继续补齐调用链。',
            'candidate_scope': candidate_scope,
            'reasons': item.get('guard_type', []),
        },
        'sink': item.get('sink', {}),
        'guard_present': guard_present,
        'guard_type': item.get('guard_type', []),
        'required_auth_state': item.get('required_auth_state', 'unknown'),
        'runtime_target': item.get('runtime_target', ''),
        'target_route': item.get('target_route', ''),
        'target_method': item.get('target_method', ''),
        'exploit_hypothesis': item.get('exploit_hypothesis', ''),
        'report_rule': family_def.get('report_rule', ''),
        'fix_patterns': family_def.get('fix_patterns', []),
        'verification_scripts': family_def.get('verification_scripts', []),
        'evidence_files': item.get('evidence_files', []),
        'reachability_score': round(reachability, 4),
        'guard_quality_score': round(guard_quality, 4),
        'exploit_clarity_score': round(exploit_clarity, 4),
        'ranking_score': ranking_score,
        'noise_flags': noise_flags,
    }


def is_strong(card: dict) -> bool:
    return (
        card.get('severity') == 'critical'
        and (card.get('transfer') or {}).get('candidate_scope') == 'same-file'
        and not card.get('guard_present')
        and card.get('ranking_score', 0.0) >= 0.60
    )


def main() -> None:
    args = parse_args()
    attack_paths = load_json(Path(args.attack_paths), {'items': []})
    vuln_map = load_json(Path(args.vuln_map), {'families': {}})
    audit_context = load_json(Path(args.audit_context), {'vuln_families': []})
    families = vuln_map.get('families', {})
    preferred = [item.get('family', '') for item in audit_context.get('vuln_families', []) if item.get('family')]

    grouped: dict[str, list[dict]] = defaultdict(list)
    seen = set()
    for item in attack_paths.get('items', []):
        family, family_def = infer_family(item, families)
        if family == 'unknown':
            continue
        key = (family, item.get('source_path', ''), item.get('sink_path', ''), (item.get('sink') or {}).get('line', 0))
        if key in seen:
            continue
        seen.add(key)
        grouped[family].append(build_card(item, family, family_def))

    cards = []
    ordered_families = preferred + [family for family in grouped.keys() if family not in preferred]
    for family in ordered_families:
        family_cards = grouped.get(family, [])
        family_cards.sort(key=lambda card: (
            -SEVERITY_ORDER.get(card.get('severity', 'unknown'), 0),
            -card.get('ranking_score', 0.0),
            card.get('guard_present', False),
            len(card.get('noise_flags', [])),
            card.get('candidate_id', '')
        ))
        selected = []
        seen_source_paths = set()
        noisy_selected = 0
        for card in family_cards:
            source_path = card.get('source_path', '')
            is_noisy = 'generated_or_mined_js' in (card.get('noise_flags') or [])
            if source_path in seen_source_paths:
                continue
            if is_noisy and noisy_selected >= 1 and len(selected) >= 1:
                continue
            selected.append(card)
            seen_source_paths.add(source_path)
            if is_noisy:
                noisy_selected += 1
            if len(selected) >= args.per_family_limit:
                break
        cards.extend(selected)

    cards.sort(key=lambda card: (
        -SEVERITY_ORDER.get(card.get('severity', 'unknown'), 0),
        -card.get('ranking_score', 0.0),
        card.get('guard_present', False),
        len(card.get('noise_flags', [])),
        card.get('family', ''),
        card.get('candidate_id', ''),
    ))
    cards = cards[:args.max_cards]
    kept = []
    family_first_kept = set()
    for card in cards:
        family = card['family']
        if family not in family_first_kept:
            kept.append(card)
            family_first_kept.add(family)
            continue
        if card.get('ranking_score', 0.0) >= 0.45:
            kept.append(card)
    cards = kept[:args.max_cards]
    family_counts = defaultdict(int)
    for card in cards:
        family_counts[card['family']] += 1
    strong_count = sum(1 for card in cards if is_strong(card))

    payload = {
        'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'attack_paths_file': str(Path(args.attack_paths)),
        'vuln_map_file': str(Path(args.vuln_map)),
        'audit_context_file': str(Path(args.audit_context)),
        'cards_generated': len(cards),
        'family_counts': dict(sorted(family_counts.items())),
        'strong_count': strong_count,
        'cards': cards,
    }
    out_json = Path(args.out_json)
    out_md = Path(args.out_md)
    out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

    lines = [
        '# Source Transfer Sink Coverage',
        '',
        f'- cards_generated: `{len(cards)}`',
        f'- family_counts: `{dict(sorted(family_counts.items()))}`',
        f'- strong_count: `{strong_count}`',
        '',
    ]
    for idx, card in enumerate(cards, 1):
        lines.extend([
            f'## {idx}. {card.get("family", "unknown")}',
            '',
            f'- source_path: `{card.get("source_path", "")}`',
            f'- sink_path: `{card.get("sink_path", "")}`',
            f'- severity: `{card.get("severity", "unknown")}`',
            f'- guard_present: `{card.get("guard_present", False)}`',
            f'- candidate_scope: `{(card.get("transfer") or {}).get("candidate_scope", "unknown")}`',
            f'- ranking_score: `{card.get("ranking_score", 0.0)}`',
            f'- reachability_score: `{card.get("reachability_score", 0.0)}`',
            f'- guard_quality_score: `{card.get("guard_quality_score", 0.0)}`',
            f'- exploit_clarity_score: `{card.get("exploit_clarity_score", 0.0)}`',
            f'- noise_flags: `{", ".join(card.get("noise_flags", [])) or "none"}`',
            f'- exploit_hypothesis: {card.get("exploit_hypothesis", "")}',
            '',
        ])
    out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print(json.dumps(payload, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
