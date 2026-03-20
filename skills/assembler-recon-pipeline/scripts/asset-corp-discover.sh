#!/usr/bin/env bash
set -euo pipefail

OUTDIR="/root/.openclaw/workspace/memory/assets"
COMPANY=""
CORP_MAP_FILE=""
SEED_FILE=""

usage() {
  cat <<USAGE
asset-corp-discover.sh --company <name> --corp-map-file <md> [--seed-file <tsv>]
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --company) COMPANY="$2"; shift 2 ;;
    --corp-map-file) CORP_MAP_FILE="$2"; shift 2 ;;
    --seed-file) SEED_FILE="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$COMPANY" ]] || { echo "[ERROR] --company 必填"; exit 1; }
[[ -n "$CORP_MAP_FILE" ]] || { echo "[ERROR] --corp-map-file 必填"; exit 1; }
mkdir -p "$OUTDIR"
DATE_FMT="$(date '+%Y-%m-%d')"
DATE_TAG="$(date '+%Y%m%d_%H%M%S')"
COMPANY_SLUG="$(python3 - "$COMPANY" <<'PY'
import re,sys
text=sys.argv[1].strip().lower()
text=re.sub(r'[^a-z0-9\u4e00-\u9fff._-]+','-',text)
text=re.sub(r'-+','-',text).strip('-')
print(text or 'company')
PY
)"
REPORT="$OUTDIR/corp-discover-${COMPANY_SLUG}-${DATE_FMT}.md"
DOMAINS="$OUTDIR/corp-discover-${COMPANY_SLUG}-${DATE_TAG}.domains.txt"
TASKS="$OUTDIR/corp-discover-${COMPANY_SLUG}-${DATE_TAG}.tasks.txt"

python3 - "$CORP_MAP_FILE" "$SEED_FILE" "$DOMAINS" "$TASKS" "$REPORT" "$COMPANY" <<'PY'
from pathlib import Path
import csv
import html
import re
import subprocess
import sys
import urllib.parse
import urllib.request

corp_map, seed_file, domains_out, tasks_out, report_out, company = sys.argv[1:7]
text = Path(corp_map).read_text(encoding='utf-8', errors='ignore')
blocks = re.split(r'^### ', text, flags=re.M)[1:]
entities = []
for block in blocks:
    lines = block.splitlines()
    name = lines[0].strip()
    domains = []
    for line in lines[1:]:
        s = line.strip()
        if s.startswith('- 域名候选:'):
            value = s.split(':', 1)[1].strip()
            if value and value != '待补充':
                domains = [x.strip() for x in value.split(',') if x.strip()]
    entities.append((name, domains))

seed_map = {}
if seed_file and Path(seed_file).exists():
    lines = Path(seed_file).read_text(encoding='utf-8', errors='ignore').splitlines()
    delim = '\t' if lines and '\t' in lines[0] else ','
    for row in csv.reader(lines, delimiter=delim):
        row = [c.strip() for c in row]
        if len(row) >= 2 and row[0].lower() not in {'entity', '公司', '主体'}:
            seed_map.setdefault(row[0], []).append(row[1])

headers = {'User-Agent': 'Mozilla/5.0'}
manual_terms = {'扫描全能王', '名片全能王', '启信宝', '启信慧眼'}
portal_roots = {
    '11467.com', '1688.com', '36kr.com', 'acebridge.net', 'aiqicha.com', 'baidu.com', 'bosszhipin.com',
    'cfi.cn', 'cninfo.com.cn', 'cnstock.com', 'eastmoney.com', 'emis.cn', 'ithome.com', 'juejin.cn',
    'mi.com', 'pedaily.cn', 'qcc.com', 'qq.com', 'shobserver.com', 'sina.com.cn', 'sohu.com',
    'sse.com.cn', 'stockstar.com', 'thepaper.cn', 'wikipedia.org', 'xueqiu.com', 'yahoo.com', 'zhipin.com'
}
infra_roots = {
    'alibaba.com', 'alicdn.com', 'aliyuncs.com', 'bing.com', 'cloudflare.com', 'example.com',
    'facebook.com', 'google.com', 'googleapis.com', 'gstatic.com', 'twitter.com', 'weibo.com', '163.com', '126.com'
}
ignore_roots = portal_roots | infra_roots


def clean_text(s: str) -> str:
    s = re.sub(r'<script.*?</script>', ' ', s, flags=re.S | re.I)
    s = re.sub(r'<style.*?</style>', ' ', s, flags=re.S | re.I)
    s = re.sub(r'<[^>]+>', ' ', s)
    s = html.unescape(s)
    s = re.sub(r'\s+', ' ', s)
    return s.strip()

def registrable(host: str) -> str:
    host = host.lower().strip('. ')
    if '://' in host:
        host = urllib.parse.urlparse(host).netloc or host
    host = host.split(':')[0]
    parts = [p for p in host.split('.') if p]
    if len(parts) <= 2:
        return host
    special = {'com.cn', 'net.cn', 'org.cn', 'gov.cn'}
    tail2 = '.'.join(parts[-2:])
    tail3 = '.'.join(parts[-3:])
    if tail2 in special and len(parts) >= 3:
        return tail3
    return '.'.join(parts[-2:])

def short_company_name(name: str) -> str:
    name = re.sub(r'(股份)?有限公司$', '', name)
    name = re.sub(r'科技发展$', '', name)
    return name.strip()

company_tokens = {company, short_company_name(company)}
entity_tokens = {name for name, _ in entities}
entity_tokens |= {short_company_name(name) for name, _ in entities}
entity_tokens = {x for x in entity_tokens if x}


def fetch_raw(url: str, timeout: int = 15) -> str:
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode('utf-8', 'ignore')

def fetch_text(url: str, timeout: int = 15) -> str:
    return clean_text(fetch_raw(url, timeout=timeout))

def extract_domains_from_text(text: str):
    pattern = re.compile(r'(?<![A-Za-z0-9-])([A-Za-z0-9][A-Za-z0-9.-]+\.[A-Za-z]{2,})(?![A-Za-z0-9-])')
    out = set()
    for host in pattern.findall(text):
        host = host.lower().strip('.').strip()
        if not host or '..' in host:
            continue
        if host.startswith('www.'):
            out.add(host[4:])
        out.add(host)
    return out

def extract_product_terms(text: str):
    text = clean_text(text)
    terms = set()
    patterns = [
        r'旗下(?:拥有|产品包括|产品有|产品为|产品|品牌)?([^。；\n]{0,80}?)(?:核心产品|产品|品牌)',
        r'C端产品(?:（如|\(如|包括|有)?([^。；\n）\)]{1,80})',
        r'包括[:：]?([^。；\n]{1,80}?)(?:等产品|等品牌|产品|品牌)'
    ]
    for pat in patterns:
        for seg in re.findall(pat, text):
            for item in re.split(r'[、,，/\|及和与()]', seg):
                item = item.strip(' ：:;；,.，。"“”')
                if 2 <= len(item) <= 12 and re.search(r'[\u4e00-\u9fffA-Za-z]{2,}', item):
                    if item not in company_tokens and item not in entity_tokens:
                        terms.add(item)
    return terms | {t for t in manual_terms if t in text}

def ddg_search(query: str, limit: int = 6):
    url = 'https://duckduckgo.com/html/?q=' + urllib.parse.quote(query)
    raw = fetch_raw(url, timeout=20)
    items = re.findall(
        r'<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>.*?(?:<a[^>]*class="result__snippet"[^>]*>(.*?)</a>|<div[^>]*class="result__snippet"[^>]*>(.*?)</div>)',
        raw,
        re.S,
    )
    out = []
    for href, title_html, s1, s2 in items[:limit]:
        parsed = urllib.parse.urlparse(href)
        if 'duckduckgo.com' in (parsed.netloc or ''):
            qs = urllib.parse.parse_qs(parsed.query)
            href = qs.get('uddg', [href])[0]
        out.append({
            'query': query,
            'url': href,
            'root': registrable(href),
            'title': clean_text(title_html),
            'snippet': clean_text(s1 or s2 or ''),
        })
    return out

def verify_root_homepage(root: str, term: str = ''):
    for url in [f'https://www.{root}', f'https://{root}']:
        try:
            body = fetch_text(url, timeout=12)
        except Exception:
            continue
        reasons = []
        for tok in company_tokens:
            if tok and tok in body:
                reasons.append(f'主页正文提到主体:{tok}')
                break
        if term and term in body:
            reasons.append(f'主页正文提到品牌词:{term}')
        for t in manual_terms:
            if t in body and f'主页正文提到品牌词:{t}' not in reasons:
                reasons.append(f'主页正文提到产品词:{t}')
                break
        if reasons:
            return reasons
    return []

def extract_internal_paths(raw: str):
    paths = set()
    for path in re.findall(r'href=["\'](/[^"\'#?\s>]+)["\']', raw):
        if path.startswith('//'):
            continue
        if len(path) > 48:
            continue
        if path.count('/') > 2:
            continue
        low = path.lower()
        if any(x in low for x in ['/solution', '/contact', '/investor', '/about', '/news', '/join', '/campus']):
            continue
        if re.fullmatch(r'/[a-z0-9-]{2,24}', low):
            paths.add(path)
    return sorted(paths)

seed_roots = set()
all_domains = set()
page_sibling_roots = set()
product_terms = set(manual_terms)

for entity, domains in entities:
    seeds = list(dict.fromkeys(domains + seed_map.get(entity, [])))
    for domain in seeds:
        root = registrable(domain)
        if root:
            seed_roots.add(root)
        all_domains.add(domain)
        try:
            out = subprocess.check_output(['subfinder', '-d', domain, '-silent'], text=True, stderr=subprocess.DEVNULL, timeout=60)
            for line in out.splitlines():
                host = line.strip().lower()
                if host:
                    all_domains.add(host)
        except Exception:
            pass
        for url in [f'https://{domain}', f'https://www.{domain}', f'https://{domain}/about', f'https://{domain}/product']:
            try:
                body = fetch_text(url, timeout=12)
            except Exception:
                continue
            product_terms.update(extract_product_terms(body))
            for host in extract_domains_from_text(body):
                root2 = registrable(host)
                if root2 not in seed_roots and root2 not in ignore_roots:
                    page_sibling_roots.add(root2)

# Step 1: 先找公司官方主站
corp_root_candidates = {}
corp_queries = [f'{company} {root}' for root in sorted(seed_roots)]
for query in corp_queries:
    try:
        results = ddg_search(query)
    except Exception:
        continue
    for item in results:
        root = item['root']
        if not root or root in seed_roots or root in ignore_roots:
            continue
        text_blob = ' '.join([item['title'], item['snippet'], item['query']])
        if not any(tok and tok in text_blob for tok in company_tokens):
            continue
        homepage_reasons = verify_root_homepage(root)
        if not homepage_reasons:
            continue
        info = corp_root_candidates.setdefault(root, {'score': 0, 'reasons': [], 'queries': set(), 'url': item['url']})
        info['score'] += 10
        info['reasons'].extend(['搜索结果提到公司主体'] + homepage_reasons)
        info['queries'].add(query)
        info['url'] = f'https://www.{root}'
        product_terms.update(extract_product_terms(item['title'] + '。' + item['snippet']))

verified_corp_roots = sorted(corp_root_candidates.items(), key=lambda x: (-x[1]['score'], x[0]))
for root, _ in verified_corp_roots:
    all_domains.add(root)
    all_domains.add('www.' + root)

# Step 2: 从集团官网产品页向外抽兄弟主域名
sibling_candidates = {}
for corp_root, corp_info in verified_corp_roots[:3]:
    try:
        home_raw = fetch_raw(f'https://www.{corp_root}', timeout=15)
    except Exception:
        continue
    paths = extract_internal_paths(home_raw)[:12]
    for path in paths:
        try:
            page_raw = fetch_raw(f'https://www.{corp_root}{path}', timeout=15)
        except Exception:
            continue
        page_text = clean_text(page_raw)
        page_terms = [t for t in product_terms if t in page_text]
        if not page_terms and not any(t in path.lower() for t in ['cam', 'qixin', 'textin']):
            continue
        ext_urls = set(re.findall(r'https?://[^"\'\s>]+', page_raw))
        for url in ext_urls:
            root = registrable(url)
            if not root or root in seed_roots or root == corp_root or root in ignore_roots:
                continue
            info = sibling_candidates.setdefault(root, {'score': 0, 'reasons': [], 'queries': set(), 'brands': set(), 'url': url})
            info['score'] += 12
            info['reasons'].append(f'集团官网产品页外链:{corp_root}{path}')
            info['brands'].update(page_terms[:3])
            info['queries'].add(f'{corp_root}{path}')
            info['url'] = url

# Step 3: 用品牌词直搜补漏
priority_terms = sorted({t for t in product_terms if 2 <= len(t) <= 12})[:8]
for term in priority_terms:
    query = f'{company} {term}'
    try:
        results = ddg_search(query)
    except Exception:
        continue
    for item in results:
        root = item['root']
        if not root or root in seed_roots or root in ignore_roots:
            continue
        text_blob = ' '.join([item['title'], item['snippet'], item['query']])
        if term not in text_blob:
            continue
        homepage_reasons = verify_root_homepage(root, term=term)
        if not homepage_reasons:
            continue
        info = sibling_candidates.setdefault(root, {'score': 0, 'reasons': [], 'queries': set(), 'brands': set(), 'url': item['url']})
        info['score'] += 9
        info['reasons'].extend(['搜索结果提到品牌词:' + term] + homepage_reasons)
        info['queries'].add(query)
        info['brands'].add(term)
        info['url'] = f'https://www.{root}'

verified_siblings = []
for root, info in sibling_candidates.items():
    uniq = []
    for reason in info['reasons']:
        if reason not in uniq:
            uniq.append(reason)
    info['reasons'] = uniq[:8]
    info['queries'] = sorted(info['queries'])
    info['brands'] = sorted(info['brands'])
    if info['score'] >= 9:
        verified_siblings.append((root, info))
        all_domains.add(root)
        all_domains.add('www.' + root)

all_domains = sorted(all_domains)
verified_corp_roots = sorted(verified_corp_roots, key=lambda x: (-x[1]['score'], x[0]))
verified_siblings = sorted(verified_siblings, key=lambda x: (-x[1]['score'], x[0]))
page_sibling_roots = sorted(page_sibling_roots - seed_roots)

Path(domains_out).write_text('\n'.join(all_domains) + ('\n' if all_domains else ''), encoding='utf-8')
Path(tasks_out).write_text(
    '\n'.join([f'bash /root/.openclaw/workspace/scripts/asset-stack.sh -m snapshot -d {d} --company "{company}"' for d in all_domains]) + ('\n' if all_domains else ''),
    encoding='utf-8',
)

report = [f'# 公司主体域名发现 — {company}', '', '## 纳入实体', '']
for entity, domains in entities:
    seeds = list(dict.fromkeys(domains + seed_map.get(entity, [])))
    report.append(f'### {entity}')
    report.append(f'- 已知种子域名: {", ".join(seeds) if seeds else "无"}')
    report.append('')

report.extend(['## 提取到的品牌/产品词', ''])
report.extend([f'- {x}' for x in priority_terms] or ['- 无'])
report.extend(['', '## 公司官方主域名候选', ''])
if verified_corp_roots:
    for root, info in verified_corp_roots:
        report.append(f'- {root} | 评分={info["score"]} | 证据={"；".join(info["reasons"][:4])}')
else:
    report.append('- 无')

report.extend(['', '## 域名候选', ''])
report.extend([f'- {d}' for d in all_domains] or ['- 无'])
report.extend(['', '## 兄弟主域名候选（多源证据）', ''])
if verified_siblings:
    for root, info in verified_siblings:
        report.append(f'### {root}')
        report.append(f'- 评分: {info["score"]}')
        report.append(f'- 相关品牌词: {", ".join(info["brands"]) if info["brands"] else "无"}')
        report.append(f'- 命中查询: {" | ".join(info["queries"][:4]) if info["queries"] else "无"}')
        report.append(f'- 证据: {"；".join(info["reasons"])}')
        report.append(f'- 参考入口: {info["url"]}')
        report.append('')
else:
    report.append('- 无')
    report.append('')

report.extend(['## 页面正文抽取到的兄弟主域名候选', ''])
report.extend([f'- {d}' for d in page_sibling_roots] or ['- 无'])
report.extend(['', '## 后续快照任务', ''])
report.extend([f'- `bash /root/.openclaw/workspace/scripts/asset-stack.sh -m snapshot -d {d} --company "{company}"`' for d in all_domains] or ['- 无'])
Path(report_out).write_text('\n'.join(report) + '\n', encoding='utf-8')
print(report_out)
PY
