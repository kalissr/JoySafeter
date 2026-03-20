#!/usr/bin/env bash
# asset-web-scrape.sh — 基于 Scrapling 的网页深挖侦察
set -euo pipefail

TARGET=""
INPUT_FILE=""
OUTDIR=""
MAX_TARGETS=5
TIMEOUT_MS=30000

usage() {
  cat <<USAGE
asset-web-scrape.sh — 基于 Scrapling 的网页深挖侦察

用法:
  asset-web-scrape.sh -t <url> -o <outdir>
  asset-web-scrape.sh -i <url_file> -o <outdir> [--max 5]

选项:
  -t, --target      单个目标 URL
  -i, --input       URL 列表文件
  -o, --outdir      输出目录
  --max             最多处理目标数（默认 5）
  --timeout-ms      浏览器抓取超时毫秒（默认 30000）
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--target) TARGET="$2"; shift 2 ;;
    -i|--input) INPUT_FILE="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    --max) MAX_TARGETS="$2"; shift 2 ;;
    --timeout-ms) TIMEOUT_MS="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$OUTDIR" ]] || { echo "[ERROR] 必须指定输出目录"; exit 1; }
[[ -n "$TARGET" || -n "$INPUT_FILE" ]] || { echo "[ERROR] 必须指定 -t 或 -i"; exit 1; }
mkdir -p "$OUTDIR"

python3 - "$TARGET" "$INPUT_FILE" "$OUTDIR" "$MAX_TARGETS" "$TIMEOUT_MS" <<'PY'
from __future__ import annotations
import json
import re
import sys
from pathlib import Path
from urllib.parse import urljoin, urlparse

single_target, input_file, outdir_raw, max_targets_raw, timeout_raw = sys.argv[1:6]
outdir = Path(outdir_raw)
outdir.mkdir(parents=True, exist_ok=True)
max_targets = int(max_targets_raw)
timeout_ms = int(timeout_raw)

try:
    from scrapling.fetchers import Fetcher, StealthyFetcher
except Exception as exc:
    print(f"[ERROR] Scrapling 不可用: {exc}")
    raise SystemExit(2)

interesting_re = re.compile(
    r"(login|signin|signup|register|admin|manage|dashboard|console|api|graphql|swagger|docs|openapi|auth|oauth|sso|callback|upload|file|avatar|media|attachment|import|export|backup|debug|health|metrics|ws|websocket|socket|password|reset|forgot)",
    re.I,
)
api_like_re = re.compile(r"/(api|graphql|v1|v2|v3|swagger|openapi|docs)(/|$)", re.I)


def normalize_urls() -> list[str]:
    urls: list[str] = []
    if single_target:
        urls.append(single_target.strip())
    if input_file:
        p = Path(input_file)
        if p.exists():
            for line in p.read_text(encoding='utf-8', errors='ignore').splitlines():
                line = line.strip()
                if not line:
                    continue
                candidate = line.split()[0]
                if candidate.startswith(('http://', 'https://')):
                    urls.append(candidate)
    deduped: list[str] = []
    seen = set()
    for url in urls:
        if url not in seen:
            seen.add(url)
            deduped.append(url)
    return deduped[:max_targets]


def same_origin(seed: str, target: str) -> bool:
    a = urlparse(seed)
    b = urlparse(target)
    return a.scheme == b.scheme and a.netloc == b.netloc


def pick_fetch_mode(text: str, title: str) -> bool:
    combined = f"{title}\n{text}".lower()
    if 'javascript is disabled' in combined:
        return True
    if len(combined.strip()) < 300:
        return True
    if 'enable javascript' in combined or 'just a moment' in combined:
        return True
    return False


def fetch_page(url: str):
    attempts = []
    # 快速路径：TLS 指纹 + 伪装请求头
    try:
        page = Fetcher.get(url, impersonate='chrome', stealthy_headers=True, timeout=max(10, timeout_ms // 1000))
        text = page.get_all_text()[:4000] if hasattr(page, 'get_all_text') else ''
        title = ''
        try:
            title_nodes = page.css('title')
            title = title_nodes[0].get_all_text().strip() if title_nodes else ''
        except Exception:
            pass
        if not pick_fetch_mode(text, title):
            return page, 'fetcher', attempts
        attempts.append('fetcher_js_placeholder')
    except Exception as exc:
        attempts.append(f'fetcher_failed:{type(exc).__name__}')

    # 慢速路径：真实浏览器渲染
    page = StealthyFetcher.fetch(url, headless=True, network_idle=True, timeout=timeout_ms)
    return page, 'stealthy', attempts


def text_of(node) -> str:
    try:
        return re.sub(r'\s+', ' ', node.get_all_text()).strip()
    except Exception:
        return ''


def analyze(url: str) -> dict:
    page, mode, attempts = fetch_page(url)
    title = ''
    title_nodes = page.css('title')
    if title_nodes:
        title = text_of(title_nodes[0])
    page_text = page.get_all_text() if hasattr(page, 'get_all_text') else ''
    internal_links = []
    interesting_links = []
    script_urls = []
    forms = []

    seen_links = set()
    for node in page.css('a[href]')[:500]:
        href = (node.attrib.get('href') or '').strip()
        if not href:
            continue
        full = urljoin(url, href)
        if same_origin(url, full) and full not in seen_links:
            seen_links.add(full)
            internal_links.append(full)
            label = text_of(node)
            if interesting_re.search(full) or interesting_re.search(label):
                interesting_links.append({'url': full, 'label': label[:120]})

    seen_scripts = set()
    for node in page.css('script[src]')[:200]:
        src = (node.attrib.get('src') or '').strip()
        if not src:
            continue
        full = urljoin(url, src)
        if full not in seen_scripts:
            seen_scripts.add(full)
            script_urls.append(full)

    for form in page.css('form')[:50]:
        action = urljoin(url, (form.attrib.get('action') or '').strip())
        method = (form.attrib.get('method') or 'GET').upper()
        form_info = {'action': action or url, 'method': method}
        inputs = []
        for inp in form.css('input[name], textarea[name], select[name]')[:30]:
            name = (inp.attrib.get('name') or '').strip()
            kind = (inp.attrib.get('type') or inp.root.tag or 'field').strip()
            if name:
                inputs.append({'name': name, 'type': kind})
        form_info['inputs'] = inputs
        forms.append(form_info)

    interesting_paths = []
    seen_paths = set()
    for link in internal_links + script_urls:
        parsed = urlparse(link)
        path = parsed.path or '/'
        if (interesting_re.search(path) or api_like_re.search(path)) and link not in seen_paths:
            seen_paths.add(link)
            interesting_paths.append(link)

    return {
        'url': url,
        'fetch_mode': mode,
        'attempts': attempts,
        'title': title,
        'text_sample': re.sub(r'\s+', ' ', page_text)[:500],
        'internal_links_count': len(internal_links),
        'interesting_links_count': len(interesting_links),
        'script_count': len(script_urls),
        'forms_count': len(forms),
        'interesting_paths_count': len(interesting_paths),
        'internal_links': internal_links[:200],
        'interesting_links': interesting_links[:80],
        'script_urls': script_urls[:120],
        'forms': forms,
        'interesting_paths': interesting_paths[:120],
    }


targets = normalize_urls()
if not targets:
    print('[ERROR] 没有可分析的 URL')
    raise SystemExit(1)

results = []
for target in targets:
    try:
        print(f'[INFO] 深挖 {target}')
        results.append(analyze(target))
    except Exception as exc:
        results.append({
            'url': target,
            'error': f'{type(exc).__name__}: {exc}',
            'fetch_mode': 'failed',
            'internal_links_count': 0,
            'interesting_links_count': 0,
            'script_count': 0,
            'forms_count': 0,
            'interesting_paths_count': 0,
            'internal_links': [],
            'interesting_links': [],
            'script_urls': [],
            'forms': [],
            'interesting_paths': [],
        })

success_count = sum(1 for x in results if not x.get('error'))
json_path = outdir / 'web-scrape-summary.json'
json_path.write_text(json.dumps({'targets': results}, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

link_lines = []
interesting_lines = []
for item in results:
    for link in item.get('internal_links', []):
        link_lines.append(link)
    for link in item.get('interesting_paths', []):
        interesting_lines.append(link)
for item in results:
    for obj in item.get('interesting_links', []):
        interesting_lines.append(obj.get('url', ''))

(outdir / 'web-scrape-links.txt').write_text('\n'.join(sorted({x for x in link_lines if x})) + ('\n' if link_lines else ''), encoding='utf-8')
(outdir / 'interesting-endpoints.txt').write_text('\n'.join(sorted({x for x in interesting_lines if x})) + ('\n' if interesting_lines else ''), encoding='utf-8')

lines = ['# 网页深挖侦察报告', '']
lines.append(f'- 目标数: `{len(results)}`')
lines.append(f'- 成功数: `{sum(1 for x in results if not x.get("error"))}`')
lines.append(f'- 动态渲染数: `{sum(1 for x in results if x.get("fetch_mode") == "stealthy")}`')
lines.append('')
for item in results:
    lines.append(f'## {item.get("url", "unknown")}')
    lines.append('')
    if item.get('error'):
        lines.append(f'- 状态: 失败 `{item["error"]}`')
        lines.append('')
        continue
    lines.append(f'- 抓取方式: `{item.get("fetch_mode", "unknown")}`')
    lines.append(f'- 页面标题: `{item.get("title", "") or "未提取"}`')
    lines.append(f'- 内链数: `{item.get("internal_links_count", 0)}`')
    lines.append(f'- 高价值入口: `{item.get("interesting_links_count", 0)}`')
    lines.append(f'- JS 资源数: `{item.get("script_count", 0)}`')
    lines.append(f'- 表单数: `{item.get("forms_count", 0)}`')
    lines.append(f'- 可疑/关键路径数: `{item.get("interesting_paths_count", 0)}`')
    sample = item.get('text_sample', '')
    if sample:
        lines.append(f'- 文本样本: `{sample[:180]}`')
    if item.get('interesting_links'):
        lines.append('')
        lines.append('### 高价值入口')
        for link in item['interesting_links'][:12]:
            label = (link.get('label') or '').replace('`', '')
            lines.append(f'- `{link.get("url", "")}` {label}')
    if item.get('forms'):
        lines.append('')
        lines.append('### 表单')
        for form in item['forms'][:8]:
            input_names = ', '.join(f"{x['name']}:{x['type']}" for x in form.get('inputs', [])[:10]) or '无字段'
            lines.append(f'- `{form.get("method", "GET")}` `{form.get("action", "")}` | {input_names}')
    if item.get('interesting_paths'):
        lines.append('')
        lines.append('### 关键路径')
        for link in item['interesting_paths'][:15]:
            lines.append(f'- `{link}`')
    lines.append('')

(outdir / 'web-scrape-report.md').write_text('\n'.join(lines).rstrip() + '\n', encoding='utf-8')
if success_count == 0:
    print('[WARN] 所有目标网页深挖均失败')
    raise SystemExit(1)
print(f'[OK] 已生成: {json_path}')
print(f'[OK] 已生成: {outdir / "web-scrape-report.md"}')
print(f'[OK] 已生成: {outdir / "interesting-endpoints.txt"}')
PY
