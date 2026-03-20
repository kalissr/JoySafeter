#!/usr/bin/env python3
from pathlib import Path
import json
import sys

summary_path = Path(sys.argv[1])
log_path = Path(sys.argv[2])
out_path = Path(sys.argv[3])

summary = json.loads(summary_path.read_text(encoding='utf-8')) if summary_path.exists() else {}
log = json.loads(log_path.read_text(encoding='utf-8')) if log_path.exists() else {'experiments': []}
current = set(summary.get('signal_keys', []))
known = set()
for item in log.get('experiments', []):
    known.update(item.get('signal_keys', []))
new = sorted(current - known)
novelty_score = round(len(new) / max(len(current), 1), 4) if current else 0.0
payload = {
    'novelty_score': novelty_score,
    'new_signal_count': len(new),
    'new_signal_keys': new[:50],
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))
