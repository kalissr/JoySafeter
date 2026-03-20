#!/usr/bin/env bash
set -euo pipefail

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$WS/memory/runtime/code-analysis-latest.json"

python3 - "$WS" "$OUT" <<'PY2'
from pathlib import Path
import ast, datetime, json, re, sys, subprocess

ws = Path(sys.argv[1])
out_path = Path(sys.argv[2])
now = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')

# ── scan Go source files for known hotspot patterns ─────────────────────────
def scan_go(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    signals = []
    lines = text.splitlines()
    for i, line in enumerate(lines, 1):
        # Sequential JSON file reads (not in goroutine)
        if 'readJSON(' in line and 'go func' not in line and 'wg.Add' not in text[max(0,text.find(line)-200):text.find(line)+1]:
            context = '\n'.join(lines[max(0,i-2):i+2])
            signals.append({'type': 'sequential_read', 'line': i, 'snippet': context.strip()[:120]})
        # Sequential JSON file writes
        if 'writeJSON(' in line and 'go func' not in line and 'wg.Add' not in text[max(0,text.find(line)-200):text.find(line)+1]:
            signals.append({'type': 'sequential_write', 'line': i, 'snippet': line.strip()[:120]})
        # json.MarshalIndent inside hot loops (inner for)
        if 'json.MarshalIndent' in line and 'for ' in '\n'.join(lines[max(0,i-5):i]):
            signals.append({'type': 'marshal_in_loop', 'line': i, 'snippet': line.strip()[:120]})
        # No buffered channels on Subscribe
        if '.Subscribe(' in line and ', 1)' in line:
            signals.append({'type': 'tiny_subscribe_buf', 'line': i, 'snippet': line.strip()[:120]})
        # Shell exec inside Go (can be replaced with direct Go logic)
        if 'exec.Command("bash"' in line:
            signals.append({'type': 'shell_exec_in_go', 'line': i, 'snippet': line.strip()[:120]})
    return signals

# ── scan Python scripts for performance patterns ─────────────────────────────
def scan_python_script(path: Path):
    text = path.read_text(encoding='utf-8', errors='ignore')
    signals = []
    # Multiple open() calls without caching
    reads = len(re.findall(r'open\(|read_text\(', text))
    if reads > 4:
        signals.append({'type': 'multiple_file_reads', 'count': reads, 'path': str(path.relative_to(ws))})
    # json.dumps without ensure_ascii=False for Chinese content
    if 'json.dumps' in text and 'ensure_ascii=False' not in text:
        signals.append({'type': 'missing_ensure_ascii', 'path': str(path.relative_to(ws))})
    return signals

findings = []
for go_file in sorted((ws / 'tools/go').rglob('*.go')):
    signals = scan_go(go_file)
    if signals:
        findings.append({
            'file': str(go_file.relative_to(ws)),
            'lang': 'go',
            'signals': signals[:8]
        })

for sh_file in sorted((ws / 'scripts').glob('*.sh')):
    text = sh_file.read_text(encoding='utf-8', errors='ignore')
    # Inline python blocks with repeated file reads
    py_blocks = re.findall(r"python3 - .{0,200}", text, re.DOTALL)
    for block in py_blocks:
        reads = len(re.findall(r'read_text\(|json\.load\(', block))
        if reads > 3:
            findings.append({
                'file': str(sh_file.relative_to(ws)),
                'lang': 'shell_python',
                'signals': [{'type': 'hot_pyblock_reads', 'count': reads, 'snippet': block[:100]}]
            })
            break

payload = {
    'generated_at': now,
    'files_scanned': len(list((ws/'tools/go').rglob('*.go'))) + len(list((ws/'scripts').glob('*.sh'))),
    'findings': findings[:30],
    'summary': {
        'go_files_with_issues': sum(1 for f in findings if f['lang'] == 'go'),
        'shell_files_with_issues': sum(1 for f in findings if f['lang'] == 'shell_python'),
        'total_signals': sum(len(f['signals']) for f in findings),
    }
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'generated_at': now, 'findings': len(findings), 'summary': payload['summary']}, ensure_ascii=False, indent=2))
PY2
