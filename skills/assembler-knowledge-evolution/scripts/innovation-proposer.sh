#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$WS/scripts/lib/common.sh"
ensure_runtime_layout "$WS"

DISTILLED="$WS/memory/innovation/distilled-$(today_utc).json"
OUTFILE="$WS/memory/innovation/proposals-$(today_utc).md"
QUEUE="$WS/memory/runtime/change-queue.json"
PENALTIES="$WS/memory/runtime/proposal-penalties.json"
PAYLOAD_DIR="$WS/memory/innovation/proposal-payloads"
mkdir -p "$PAYLOAD_DIR"

[[ -f "$DISTILLED" ]] || bash "$WS/scripts/knowledge-distill.sh" >/dev/null

python3 - "$DISTILLED" "$OUTFILE" "$QUEUE" "$PAYLOAD_DIR" "$PENALTIES" <<'PY2'
from pathlib import Path
from datetime import datetime, timezone
import json
import re
import sys

data = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8'))
queue_path = Path(sys.argv[3])
queue = json.loads(queue_path.read_text(encoding='utf-8')) if queue_path.exists() else {'items': []}
penalties = json.loads(Path(sys.argv[5]).read_text(encoding='utf-8')) if Path(sys.argv[5]).exists() else {'items': {}}
penalty_items = penalties.get('items', {})
now = datetime.now(timezone.utc)
queue['items'] = [
    item for item in queue.get('items', [])
    if not (
        item.get('status') == 'queued'
        and item.get('command') == 'bash scripts/render-autonomy-status.sh'
    )
]
queue_path.write_text(json.dumps(queue, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
queued_titles = {item.get('title') for item in queue.get('items', []) if item.get('status') in {'queued', 'executed', 'promoted'}}
payload_dir = Path(sys.argv[4])
lines = ['# Innovation Proposals', '', '- Date: auto-generated', '', '## Proposed Upgrades', '']
def penalty_active(penalty):
    cooldown = penalty.get('cooldown_until', '')
    if not cooldown:
        return False
    try:
        cooldown_dt = datetime.strptime(cooldown, '%Y-%m-%d %H:%M:%S UTC').replace(tzinfo=timezone.utc)
        return cooldown_dt > now
    except ValueError:
        return False

def score_item(item):
    category = item.get('category', 'workflowOptimization')
    base = {'qualityUpgrade': 90, 'newCapability': 80, 'workflowOptimization': 60}.get(category, 50)
    score = base
    if item.get('proposed_skill'):
        score += 15
    if item.get('evidence'):
        score += 10
    experiment = item.get('experiment', '')
    if experiment and experiment != 'Create a minimal implementation experiment':
        score += 5
    penalty = penalty_items.get(category, {})
    score -= int(penalty.get('score_penalty', 0))
    if penalty_active(penalty):
        score -= 20
    return score, penalty

ranked = []
for item in data.get('items', []):
    score, penalty = score_item(item)
    item = dict(item)
    item['_score'] = score
    item['_penalty'] = penalty
    ranked.append(item)
ranked.sort(key=lambda item: (-item['_score'], item.get('title', '')))
selected = None
for item in ranked[:5]:
    skill = item.get('proposed_skill') or '待补充'
    title = item.get('title', '')
    penalty = item.get('_penalty', {})
    cooldown = penalty.get('cooldown_until', '')
    cooldown_active = penalty_active(penalty)
    lines.append(f"- [{item['category']}] {title} | {skill} | score={item['_score']} | penalty={penalty.get('score_penalty', 0)} | streak={penalty.get('success_streak', 0)}")
    low_signal = title.endswith('条目数: 12') or '条目数:' in title
    if cooldown_active:
        continue
    if not selected and title not in queued_titles and not low_signal:
        selected = item
Path(sys.argv[2]).write_text('\n'.join(lines) + '\n', encoding='utf-8')
if selected:
    slug = re.sub(r'[^a-z0-9._-]+', '-', selected.get('id', selected['title']).lower()).strip('-') or 'proposal'
    payload_path = payload_dir / f'{slug}.json'
    payload_path.write_text(json.dumps(selected, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({'selected_title': selected['title'], 'payload_path': str(payload_path.relative_to(payload_dir.parent.parent))}, ensure_ascii=False))
else:
    print(json.dumps({'selected_title': '', 'payload_path': ''}, ensure_ascii=False))
PY2

selection="$(python3 - "$DISTILLED" "$QUEUE" "$PENALTIES" <<'PY2'
from pathlib import Path
from datetime import datetime, timezone
import json
import sys

data = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8'))
queue = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8')) if Path(sys.argv[2]).exists() else {'items': []}
penalties = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8')) if Path(sys.argv[3]).exists() else {'items': {}}
queued_titles = {item.get('title') for item in queue.get('items', []) if item.get('status') in {'queued', 'executed', 'promoted'}}
now = datetime.now(timezone.utc)
def penalty_active(penalty):
    cooldown = penalty.get('cooldown_until', '')
    if not cooldown:
        return False
    try:
        cooldown_dt = datetime.strptime(cooldown, '%Y-%m-%d %H:%M:%S UTC').replace(tzinfo=timezone.utc)
        return cooldown_dt > now
    except ValueError:
        return False
def score_item(item):
    category = item.get('category', 'workflowOptimization')
    base = {'qualityUpgrade': 90, 'newCapability': 80, 'workflowOptimization': 60}.get(category, 50)
    score = base
    if item.get('proposed_skill'):
        score += 15
    if item.get('evidence'):
        score += 10
    experiment = item.get('experiment', '')
    if experiment and experiment != 'Create a minimal implementation experiment':
        score += 5
    score -= int(penalties.get('items', {}).get(category, {}).get('score_penalty', 0))
    return score
ranked = sorted(data.get('items', []), key=lambda item: (-score_item(item), item.get('title', '')))
for item in ranked:
    title = item.get('title', '')
    category = item.get('category', 'workflowOptimization')
    penalty = penalties.get('items', {}).get(category, {})
    if title in queued_titles or '条目数:' in title or penalty_active(penalty):
        continue
    print(json.dumps(item, ensure_ascii=False))
    break
PY2
)"

if [[ -n "$selection" ]]; then
  title="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["title"])' "$selection")"
  proposal_id="$(python3 -c 'import json,sys,re; item=json.loads(sys.argv[1]); value=item.get("id", item.get("title","proposal")).lower(); value=re.sub(r"[^a-z0-9._-]+","-",value).strip("-"); print(value or "proposal")' "$selection")"
  proposal_rel="memory/innovation/proposal-payloads/${proposal_id}.json"
  bash "$WS/scripts/change-planner.sh" \
    --goal-id 'learning-to-engineering' \
    --title "$title" \
    --change-type 'skill' \
    --risk-level 'medium' \
    --command "bash scripts/generate-skill-from-proposal.sh --proposal-file ${proposal_rel}" \
    --target-paths 'skills/generated/,memory/innovation/' \
    --notes "queued from innovation proposer | category=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("category", "workflowOptimization"))' "$selection")" >/dev/null
fi

echo "$OUTFILE"
