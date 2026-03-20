#!/usr/bin/env bash
set -euo pipefail

AUTH_CANDIDATES=""
ATTACK_PATHS=""
OUT_JSON="/root/.openclaw/workspace/memory/runtime/candidate-queue.json"
OUT_MD="/root/.openclaw/workspace/memory/runtime/candidate-queue.md"
VULN_MAP="/root/.openclaw/workspace/memory/runtime/vuln-family-map.json"
OUT_CARDS_JSON="/root/.openclaw/workspace/memory/runtime/source-transfer-sink-cards-latest.json"
OUT_CARDS_MD="/root/.openclaw/workspace/memory/runtime/source-transfer-sink-cards-latest.md"

usage() {
  cat <<'USAGE'
candidate-correlator.sh — 合并动态候选与白盒 attack paths

用法:
  candidate-correlator.sh --auth-candidates auth.json --attack-paths attack-paths.json [--vuln-map f] [--out-json f] [--out-md f] [--out-cards-json f] [--out-cards-md f]
USAGE
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --auth-candidates) AUTH_CANDIDATES="$2"; shift 2 ;;
    --attack-paths) ATTACK_PATHS="$2"; shift 2 ;;
    --vuln-map) VULN_MAP="$2"; shift 2 ;;
    --out-json) OUT_JSON="$2"; shift 2 ;;
    --out-md) OUT_MD="$2"; shift 2 ;;
    --out-cards-json) OUT_CARDS_JSON="$2"; shift 2 ;;
    --out-cards-md) OUT_CARDS_MD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -f "$AUTH_CANDIDATES" && -f "$ATTACK_PATHS" ]] || { echo '[ERROR] 缺少输入文件' >&2; exit 1; }

python3 - "$AUTH_CANDIDATES" "$ATTACK_PATHS" "$OUT_JSON" "$OUT_MD" "$VULN_MAP" "$OUT_CARDS_JSON" "$OUT_CARDS_MD" <<'PY'
from pathlib import Path
from collections import Counter
import datetime as dt
import json
import sys

auth_path = Path(sys.argv[1])
attack_path = Path(sys.argv[2])
out_json = Path(sys.argv[3])
out_md = Path(sys.argv[4])
vuln_map_path = Path(sys.argv[5])
out_cards_json = Path(sys.argv[6])
out_cards_md = Path(sys.argv[7])
auth = json.loads(auth_path.read_text(encoding='utf-8'))
attack = json.loads(attack_path.read_text(encoding='utf-8'))
vuln_map = json.loads(vuln_map_path.read_text(encoding='utf-8')) if vuln_map_path.exists() else {'families': {}}

auth_items = auth.get('items', [])
attack_items = attack.get('items', [])
families = vuln_map.get('families', {})

PROTECTED_HINTS = ('/admin', '/users', '/config', '/auth', '/permissions', '/settings', '/v1/')
DOMAIN_TO_FAMILY = {
    'authz': ['authorization_bypass', 'authentication_bypass', 'idor'],
    'xss': ['xss'],
    'ssrf': ['ssrf'],
    'file': ['path_traversal', 'idor'],
    'injection': ['command_injection', 'sql_injection', 'xxe', 'insecure_deserialization'],
    'logic': ['authentication_bypass', 'authorization_bypass', 'hardcoded_secret', 'weak_crypto'],
}

def family_matches(match, family_def):
    domain = match.get('domain', '')
    sink_type = (match.get('sink') or {}).get('type', '')
    source_type = (match.get('source') or {}).get('type', '')
    guard_types = set(match.get('guard_type') or [])
    target_route = (match.get('target_route') or '').lower()
    candidate_path = (match.get('candidate_path') or '').lower()
    aliases = [item.lower() for item in family_def.get('aliases', [])]
    match_domains = set(family_def.get('match_domains', []))
    source_types = set(family_def.get('source_types', []))
    sink_types = set(family_def.get('sink_types', []))
    sanitizer_guards = set(family_def.get('sanitizer_guards', []))
    protected_hint = any(x in candidate_path for x in ('/admin', '/auth', '/users', '/permissions', '/settings', '/v1/'))
    auth_semantic = any(x in candidate_path for x in ('/auth', '/login', '/users', '/permissions', '/settings', '/v1/'))

    score = 0
    if domain in match_domains:
        score += 5
    if source_type and source_type in source_types:
        score += 2
    if sink_type and sink_type in sink_types:
        score += 4
    if sanitizer_guards and guard_types.intersection(sanitizer_guards):
        score += 1
    if aliases and any(alias in target_route or alias in candidate_path for alias in aliases):
        score += 2
    if protected_hint and any(tag in family_def.get('aliases', []) for tag in ['auth bypass', 'login bypass', 'broken access control', 'idor']):
        score += 4
    if auth_semantic and any(name in family_def.get('aliases', []) for name in ['auth bypass', 'login bypass', 'broken access control', 'idor']):
        score += 3
    return score


def infer_family(match):
    domain = match.get('domain', '')
    candidates = DOMAIN_TO_FAMILY.get(domain, [])
    ranked = []
    for family in candidates:
        family_def = families.get(family, {})
        ranked.append((family_matches(match, family_def), family, family_def))
    for family, family_def in families.items():
        if family not in candidates:
            score = family_matches(match, family_def)
            if score > 0:
                ranked.append((score, family, family_def))
    ranked.sort(key=lambda item: (-item[0], item[1]))
    if ranked and ranked[0][0] > 0:
        _, family, family_def = ranked[0]
        return family, family_def
    return 'unknown', {}


def build_transfer_summary(candidate, match):
    reasons = []
    if 'route_exact' in match.get('reasons', []):
        reasons.append('动态路径与静态 route 精确对齐')
    elif 'route_partial' in match.get('reasons', []):
        reasons.append('动态路径与静态 route 部分对齐')
    if match.get('source_path') and match.get('sink_path'):
        if match.get('source_path') == match.get('sink_path'):
            reasons.append('source 与 sink 位于同一文件，可优先做 same-file 补链')
        else:
            reasons.append('source 与 sink 跨文件，需要沿调用链继续补 transfer')
    if match.get('guard_present') is False:
        reasons.append('当前静态路径缺少 guard，优先验证是否存在真实绕过')
    if candidate.get('signals', {}).get('sensitive_hint'):
        reasons.append('动态候选存在 sensitive_hint，优先补齐影响范围')
    if not reasons:
        reasons.append('需要沿 source -> transfer -> sink 手工补齐调用链')
    return '；'.join(reasons)


def match_score(candidate, path_item):
    score = 0
    cpath = candidate.get('path', '')
    route = path_item.get('target_route', '') or ''
    domain = path_item.get('domain', '')
    reason = []
    if route and cpath:
        if route == cpath:
            score += 100; reason.append('route_exact')
        elif route in cpath or cpath in route:
            score += 60; reason.append('route_partial')
    if any(x in cpath.lower() for x in PROTECTED_HINTS) and domain in {'auth', 'authz', 'logic'}:
        score += 35; reason.append('protected_domain_match')
    if candidate.get('signals', {}).get('sensitive_hint') and domain in {'authz', 'logic', 'file'}:
        score += 20; reason.append('sensitive_signal')
    if candidate.get('signals', {}).get('admin_hint') and domain in {'authz', 'logic'}:
        score += 15; reason.append('admin_signal')
    if path_item.get('guard_present') is False:
        score += 10; reason.append('missing_guard')
    return score, reason

items = []
matched_count = 0
family_counts = Counter()
evidence_cards = []
for cand in auth_items:
    scored = []
    for ap in attack_items:
        score, reasons = match_score(cand, ap)
        if score > 0:
            scored.append((score, reasons, ap))
    scored.sort(key=lambda x: x[0], reverse=True)
    matches = []
    for score, reasons, ap in scored[:3]:
        match = {
            'correlation_score': score,
            'reasons': reasons,
            'candidate_id': ap.get('candidate_id'),
            'domain': ap.get('domain'),
            'target_route': ap.get('target_route'),
            'source_path': ap.get('source_path'),
            'sink_path': ap.get('sink_path'),
            'source': ap.get('source'),
            'sink': ap.get('sink'),
            'guard_present': ap.get('guard_present'),
            'guard_type': ap.get('guard_type', []),
            'required_auth_state': ap.get('required_auth_state'),
            'exploit_hypothesis': ap.get('exploit_hypothesis'),
            'evidence_files': ap.get('evidence_files', []),
            'candidate_path': cand.get('path', ''),
        }
        family, family_def = infer_family(match)
        match['vuln_family'] = family
        match['family_severity'] = family_def.get('severity', 'unknown')
        match['verification_scripts'] = family_def.get('verification_scripts', [])
        match['fix_patterns'] = family_def.get('fix_patterns', [])
        match['report_rule'] = family_def.get('report_rule', '')
        match['transfer_evidence'] = {
            'summary': build_transfer_summary(cand, match),
            'candidate_scope': 'same-file' if match.get('source_path') == match.get('sink_path') else 'cross-file',
            'reasons': reasons,
        }
        matches.append(match)
    merged = dict(cand)
    merged['correlation_status'] = 'matched' if matches else 'unmatched'
    merged['static_matches'] = matches
    if matches:
        top = matches[0]
        matched_count += 1
        family_counts[top.get('vuln_family', 'unknown')] += 1
        merged['domain'] = top.get('domain', cand.get('domain', 'auth'))
        merged['source_path'] = top.get('source_path', '')
        merged['sink_path'] = top.get('sink_path', '')
        merged['source'] = top.get('source', {})
        merged['sink'] = top.get('sink', {})
        merged['guard_present'] = top.get('guard_present', False)
        merged['guard_type'] = top.get('guard_type', [])
        merged['required_auth_state'] = top.get('required_auth_state', 'unknown')
        merged['exploit_hypothesis'] = top.get('exploit_hypothesis', cand.get('candidate_reason', ''))
        merged['evidence_files'] = top.get('evidence_files', [])
        merged['vuln_family'] = top.get('vuln_family', 'unknown')
        merged['family_severity'] = top.get('family_severity', 'unknown')
        merged['verification_scripts'] = top.get('verification_scripts', [])
        merged['fix_patterns'] = top.get('fix_patterns', [])
        merged['report_rule'] = top.get('report_rule', '')
        merged['transfer_evidence'] = top.get('transfer_evidence', {})
        evidence_cards.append({
            'candidate_id': cand.get('id', ''),
            'family': top.get('vuln_family', 'unknown'),
            'severity': top.get('family_severity', 'unknown'),
            'status': 'SUSPECTED',
            'path': cand.get('path', ''),
            'method': cand.get('method', ''),
            'description': cand.get('description', ''),
            'correlation_score': top.get('correlation_score', 0),
            'source': top.get('source'),
            'transfer': top.get('transfer_evidence', {}),
            'sink': top.get('sink'),
            'guard_present': top.get('guard_present', False),
            'guard_type': top.get('guard_type', []),
            'required_auth_state': top.get('required_auth_state', 'unknown'),
            'exploit_hypothesis': top.get('exploit_hypothesis', ''),
            'report_rule': top.get('report_rule', ''),
            'fix_patterns': top.get('fix_patterns', []),
            'verification_scripts': top.get('verification_scripts', []),
            'evidence_files': top.get('evidence_files', []),
            'required_to_confirm': [
                '补齐 source -> transfer -> sink 调用链',
                '确认该路径对当前攻击者前置条件真实可达',
                '执行动态验证并判断是否可进入 report gate',
            ],
        })
    else:
        merged['domain'] = 'auth'
        merged['guard_present'] = False
        merged['guard_type'] = []
        merged['required_auth_state'] = 'unknown'
        merged['exploit_hypothesis'] = cand.get('candidate_reason', '')
        merged['evidence_files'] = []
        merged['vuln_family'] = 'unknown'
        merged['family_severity'] = 'unknown'
        merged['verification_scripts'] = []
        merged['fix_patterns'] = []
        merged['report_rule'] = ''
        merged['transfer_evidence'] = {
            'summary': '当前未建立有效静动态关联，需回到 source/path/sink 补链。',
            'candidate_scope': 'unmatched',
            'reasons': [],
        }
    items.append(merged)

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'auth_candidates_file': str(auth_path),
    'attack_paths_file': str(attack_path),
    'vuln_map_file': str(vuln_map_path) if vuln_map_path.exists() else '',
    'total': len(items),
    'matched_count': matched_count,
    'unmatched_count': len(items) - matched_count,
    'family_counts': dict(sorted(family_counts.items())),
    'items': items,
}
out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

lines = [
    '# Candidate Queue',
    '',
    f'- auth_candidates: `{len(auth_items)}`',
    f'- static_matches: `{matched_count}`',
    f'- family_counts: `{dict(sorted(family_counts.items()))}`',
    '',
    '| path | correlation | family | domain | guard | hypothesis |',
    '|------|-------------|--------|--------|-------|------------|',
]
for item in items:
    lines.append(f"| `{item.get('path','')}` | {item['correlation_status']} | {item.get('vuln_family','unknown')} | {item.get('domain','')} | {', '.join(item.get('guard_type', [])) or 'none'} | {item.get('exploit_hypothesis','')[:60]} |")
out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')

cards_payload = {
    'generated_at': payload['generated_at'],
    'auth_candidates_file': str(auth_path),
    'attack_paths_file': str(attack_path),
    'candidate_queue_file': str(out_json),
    'cards_generated': len(evidence_cards),
    'family_counts': dict(sorted(family_counts.items())),
    'cards': evidence_cards,
}
out_cards_json.write_text(json.dumps(cards_payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

card_lines = [
    '# Source Transfer Sink Cards',
    '',
    f'- cards_generated: `{len(evidence_cards)}`',
    f'- family_counts: `{dict(sorted(family_counts.items()))}`',
    '',
]
for idx, card in enumerate(evidence_cards, 1):
    card_lines.extend([
        f"## {idx}. {card.get('family', 'unknown')}",
        '',
        f"- path: `{card.get('method','')} {card.get('path','')}`",
        f"- severity: `{card.get('severity','unknown')}`",
        f"- correlation_score: `{card.get('correlation_score', 0)}`",
        f"- required_auth_state: `{card.get('required_auth_state', 'unknown')}`",
        f"- guard_type: `{', '.join(card.get('guard_type', [])) or 'none'}`",
        f"- What: {card.get('description') or card.get('exploit_hypothesis', '')}",
        f"- Why: {card.get('transfer', {}).get('summary', '')}",
        f"- How: {', '.join(card.get('fix_patterns', [])) or '补齐最小修复建议'}",
        f"- Verification: {', '.join(card.get('verification_scripts', [])) or 'manual verification'}",
        f"- Report Rule: {card.get('report_rule', '')}",
    ])
    source = card.get('source') or {}
    sink = card.get('sink') or {}
    if source:
        card_lines.append(f"- source: `{source.get('type', '')}` @ `{source.get('line', '')}` -> {source.get('snippet', '')[:120]}")
    if sink:
        card_lines.append(f"- sink: `{sink.get('type', '')}` @ `{sink.get('line', '')}` -> {sink.get('snippet', '')[:120]}")
    if card.get('evidence_files'):
        card_lines.append(f"- evidence_files: `{', '.join(card.get('evidence_files', [])[:4])}`")
    card_lines.extend(['', '升级前检查:', ''])
    for item in card.get('required_to_confirm', []):
        card_lines.append(f"- [ ] {item}")
    card_lines.append('')
out_cards_md.write_text('\n'.join(card_lines) + '\n', encoding='utf-8')

print(out_json)
print(out_md)
print(out_cards_json)
print(out_cards_md)
PY
