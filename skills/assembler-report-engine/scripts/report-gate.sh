#!/usr/bin/env bash
set -euo pipefail

POLICY_FILE=""
EXPLOIT_FILE=""
OUT_JSON="/root/.openclaw/workspace/memory/runtime/reportable-findings.json"
OUT_MD="/root/.openclaw/workspace/memory/runtime/reportable-findings.md"
WORKSPACE_ID="${OPENCLAW_WORKSPACE_ID:-}"
STS_CARDS="${OPENCLAW_STS_CARDS_JSON:-/root/.openclaw/workspace/memory/runtime/source-transfer-sink-cards-latest.json}"

usage() {
  cat <<'USAGE'
report-gate.sh — no exploit, no report

用法:
  report-gate.sh --policy policy-check.json --exploit exploit-results.json [--sts-cards cards.json] [--out-json file] [--out-md file]
USAGE
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --policy) POLICY_FILE="$2"; shift 2 ;;
    --exploit) EXPLOIT_FILE="$2"; shift 2 ;;
    --sts-cards) STS_CARDS="$2"; shift 2 ;;
    --out-json) OUT_JSON="$2"; shift 2 ;;
    --out-md) OUT_MD="$2"; shift 2 ;;
    --workspace-id) WORKSPACE_ID="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done
[[ -f "$POLICY_FILE" && -f "$EXPLOIT_FILE" ]] || { echo '[ERROR] 参数不完整' >&2; exit 1; }
mkdir -p "$(dirname "$OUT_JSON")"

python3 - "$POLICY_FILE" "$EXPLOIT_FILE" "$OUT_JSON" "$OUT_MD" "$WORKSPACE_ID" "$STS_CARDS" <<'PY'
from pathlib import Path
import datetime as dt
import json
import sys

policy_file = Path(sys.argv[1])
exploit_file = Path(sys.argv[2])
out_json = Path(sys.argv[3])
out_md = Path(sys.argv[4])
workspace_id = sys.argv[5]
sts_cards_path = Path(sys.argv[6])
policy = json.loads(policy_file.read_text(encoding='utf-8'))
exploit = json.loads(exploit_file.read_text(encoding='utf-8'))
sts_cards = json.loads(sts_cards_path.read_text(encoding='utf-8')) if sts_cards_path.exists() else {'cards': []}
exploit_map = {item.get('id'): item for item in exploit.get('items', [])}
card_map = {(card.get('candidate_id', ''), card.get('method', ''), card.get('path', '')): card for card in sts_cards.get('cards', [])}

reportable = []
backlog = []
for item in policy.get('items', []):
    exp = exploit_map.get(item.get('id'))
    card = card_map.get((item.get('id', ''), item.get('method', ''), item.get('path', ''))) or (item.get('source_transfer_sink_card') or {})
    has_exploit = bool(exp and exp.get('exploit_proven'))
    has_screenshot = bool(exp and exp.get('evidence', {}).get('screenshot'))
    has_whitebox = bool(card)
    whitebox_strength = item.get('whitebox_evidence_strength', 'none')
    gate_pass = item.get('policy_verdict') == 'vulnerability_candidate' and has_exploit and has_screenshot
    merged = {
        **item,
        'exploit_result': exp or {},
        'source_transfer_sink_card': card,
        'whitebox_evidence_used': has_whitebox,
        'whitebox_evidence_strength': whitebox_strength,
        'gate_pass': gate_pass,
        'gate_reasons': [],
        'gate_confidence': 'high' if gate_pass and has_whitebox and whitebox_strength in {'medium', 'strong'} else ('medium' if gate_pass else 'low'),
    }
    if item.get('policy_verdict') != 'vulnerability_candidate':
        merged['gate_reasons'].append('policy_verdict 不允许直接进入最终报告')
    if not has_exploit:
        merged['gate_reasons'].append('没有 exploit proof')
    if not has_screenshot:
        merged['gate_reasons'].append('没有截图/页面证据')
    if not has_whitebox:
        merged['gate_reasons'].append('没有 source-transfer-sink 白盒证据卡')
    else:
        merged['gate_reasons'].append(f"白盒证据: family={card.get('family','unknown')} strength={whitebox_strength}")
    if gate_pass:
        reportable.append(merged)
    else:
        backlog.append(merged)

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'workspace_id': workspace_id,
    'policy_file': str(policy_file),
    'exploit_file': str(exploit_file),
    'sts_cards_file': str(sts_cards_path) if sts_cards_path.exists() else '',
    'reportable_count': len(reportable),
    'backlog_count': len(backlog),
    'whitebox_evidence_backed_reportable': sum(1 for i in reportable if i.get('whitebox_evidence_used')),
    'reportable': reportable,
    'backlog': backlog,
}
out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
lines = [
    '# Report Gate 结果',
    '',
    f'- reportable: `{len(reportable)}`',
    f'- backlog: `{len(backlog)}`',
    f'- whitebox-backed-reportable: `{payload["whitebox_evidence_backed_reportable"]}`',
    '',
    '规则: 没有 exploit evidence、没有截图/请求证据、或者 policy 不允许，一律不进最终报告。白盒证据卡不是唯一条件，但会进入 gate reasons 和置信度。',
    '',
]
if reportable:
    lines += ['## 可进入最终报告', '']
    for item in reportable:
        lines.append(f"- `{item['path']}` | screenshot=`{item['exploit_result'].get('evidence', {}).get('screenshot','')}` | confidence=`{item.get('gate_confidence','low')}`")
        lines.append(f"  - hypothesis: {item.get('exploit_hypothesis','')[:120]}")
        if item.get('source_transfer_sink_card'):
            lines.append(f"  - whitebox: family={item['source_transfer_sink_card'].get('family','unknown')} | strength={item.get('whitebox_evidence_strength','none')}")
        lines.append(f"  - evidence: {item['exploit_result'].get('evidence', {}).get('details','')[:160]}")
if backlog:
    lines += ['', '## 被 gate 拦下', '']
    for item in backlog[:20]:
        lines.append(f"- `{item['path']}` | {', '.join(item['gate_reasons'])}")
out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(out_json)
print(out_md)
PY
