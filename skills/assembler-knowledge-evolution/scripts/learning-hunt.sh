#!/usr/bin/env bash
set -euo pipefail

WS="/root/.openclaw/workspace"
MIN_COUNT="20"
MAX_COUNT="30"
DATE_TAG="$(date '+%Y-%m-%d')"
OUTFILE="$WS/memory/learning/$DATE_TAG.md"
LOGDIR="$WS/memory/learning/logs"
LOGFILE="$LOGDIR/${DATE_TAG}-hunt.log"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --min) MIN_COUNT="$2"; shift 2 ;;
    --max) MAX_COUNT="$2"; shift 2 ;;
    *) echo "[ERROR] 未知参数: $1"; exit 1 ;;
  esac
done

mkdir -p "$LOGDIR"
exec >> "$LOGFILE" 2>&1

echo "=== learning-hunt $(date '+%Y-%m-%d %H:%M:%S UTC') ==="

python3 - "$OUTFILE" "$DATE_TAG" "$MIN_COUNT" "$MAX_COUNT" << 'PY'
import html
import json
import re
import subprocess
import sys
import time
import urllib.request
import urllib.parse
import xml.etree.ElementTree as ET
from urllib.parse import quote

outfile, date_tag, min_count, max_count = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
UA = {"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36"}
RELEVANT_KEYS = ['vuln', '漏洞', 'poc', 'exploit', 'rce', 'ssrf', 'xss', 'sqli', 'sql', 'oauth', 'jwt', 'auth', 'upload', 'uploads', 'deserialization', 'xxe', 'ssti', 'security', 'bug bounty', 'recon', 'endpoint', 'endpoints', 'csrf', 'rate limit']
NEGATIVE_KEYS = ['大会', '报名', '公告', '培训', '课程', '招聘', '活动', '议程', '直播', '推荐阅读', '入门', '初学者', 'agent', 'desktop installer', 'personal ai', 'web3', 'nft', 'bee should be able to fly', 'call for nominations', 'nominations open', 'voting is live']
GITHUB_STRONG_KEYS = ['cve', 'poc', 'proof of concept', 'exploit', 'vulnerability', 'advisory', 'rce', 'ssrf', 'xss', 'sqli', 'sql injection', 'auth bypass', 'oauth', 'jwt', 'file upload', 'deserialization', 'xxe', 'ssti']
GITHUB_CONTEXT_KEYS = ['security', 'bug bounty', 'pentest', 'red team', 'recon', 'fuzz', 'fuzzer', 'scanner', '漏洞', 'web security', 'offensive', 'advisory', 'endpoint', 'rate limit']
GITHUB_NEGATIVE_KEYS = ['agent', 'ai', 'llm', 'prompt', 'awesome', 'roadmap', 'course', 'training', 'skills', 'checklist', 'interview', 'curriculum', 'installer', 'personal ai', 'web3', 'nft', 'collection', 'cheatsheet']
GENERIC_GITHUB_TITLES = {'skills', 'security-tools', 'awesome-security', 'awesome security'}
GENERIC_GITHUB_PATTERNS = ['my collection', 'collection of', 'various security tools', 'awesome list', 'cheatsheet', 'payload collection', 'for beginners', 'complete guide']
CLASSIFY_RULES = [
    ('Web 漏洞', 'XSS', ['xss', 'cross site scripting'], 8),
    ('Web 漏洞', 'SSRF', ['ssrf', 'server side request forgery'], 8),
    ('Web 漏洞', 'RCE', ['rce', 'remote code execution', 'command execution'], 8),
    ('Web 漏洞', 'XXE', ['xxe', 'xml external entity'], 8),
    ('Web 漏洞', 'SSTI', ['ssti', 'template injection'], 8),
    ('Web 漏洞', '反序列化', ['deserialization', 'deserialize'], 7),
    ('Web 漏洞', '文件上传', ['upload', 'uploads', 'file upload', 'image upload'], 7),
    ('Web 漏洞', 'SQL 注入', ['sql injection', 'sqli'], 7),
    ('Web 漏洞', '限流 / 业务逻辑', ['rate limit', 'missing rate limit'], 7),
    ('认证 / 授权', '认证 / 授权', ['oauth', 'jwt', 'saml', 'authentication', 'authorization', 'auth bypass', 'account takeover'], 6),
    ('工具与自动化', 'CVE / PoC', ['cve', 'poc', 'proof of concept', 'exploit', 'advisory'], 5),
    ('浏览器安全', '浏览器安全', ['browser', 'chrome', 'firefox'], 5),
    ('二进制 / 逆向 / Pwn', '二进制 / 逆向', ['kernel', 'binary', 'pwn', 'reverse'], 5),
    ('云安全 / 容器安全', '云安全 / 容器安全', ['cloud', 'container', 'docker', 'kubernetes'], 5),
    ('工具与自动化', '侦察 / Recon', ['recon', 'enumeration', 'asset discovery', 'endpoint', 'endpoints'], 4),
]

DEEP_EXTRACT_TOP_N = 5


def fetch_text(url, timeout=25, headers=None):
    req = urllib.request.Request(url, headers=headers or UA)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode('utf-8', 'ignore')


def clean_text(text):
    text = html.unescape(text or '')
    text = re.sub(r'!\[[^\]]*\]\([^)]+\)', ' ', text)
    text = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', text)
    text = re.sub(r'https?://\S+', ' ', text)
    text = re.sub('<[^>]+>', ' ', text)
    text = text.replace('Continue reading on Medium »', ' ')
    text = re.sub(r'Continue reading.*$', ' ', text, flags=re.I)
    return re.sub(r'\s+', ' ', text).strip(' -|;')


def clean_summary(text, title=''):
    summary = clean_text(text)
    title_text = clean_text(title)
    if title_text and summary.lower().startswith(title_text.lower()):
        summary = summary[len(title_text):].lstrip(' -:|')
    summary = re.sub(r'^[^A-Za-z0-9一-鿿]{0,3}\s*Author:\s*[^|]+\|\s*', '', summary, flags=re.I)
    summary = re.sub(r'^author:\s*[^|]+\|\s*', '', summary, flags=re.I)
    summary = re.sub(r'^update:\s*', '', summary, flags=re.I)
    summary = re.sub(r'^[^A-Za-z0-9一-鿿]+', '', summary)
    return summary[:220]


def normalized_text(*parts):
    return clean_text(' '.join(part for part in parts if part)).lower()


def contains_keyword(text, keyword):
    text = (text or '').lower()
    keyword = (keyword or '').strip().lower()
    if not keyword:
        return False
    if re.search(r'[a-z0-9]', keyword):
        pattern = r'(?<![a-z0-9])' + re.escape(keyword) + r'(?![a-z0-9])'
        return re.search(pattern, text) is not None
    return keyword in text


def keyword_hits(text, keywords):
    return sum(1 for key in keywords if contains_keyword(text, key))


def normalize_link(url):
    url = (url or '').strip()
    if not url:
        return ''
    parsed = urllib.parse.urlsplit(url)
    query = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
    keep_query = []
    if 'youtube.com' in parsed.netloc or 'youtu.be' in parsed.netloc:
        keep_query = [(k, v) for k, v in query if k == 'v']
    normalized_query = urllib.parse.urlencode(keep_query)
    normalized = urllib.parse.urlunsplit((parsed.scheme, parsed.netloc.lower(), parsed.path.rstrip('/'), normalized_query, ''))
    return normalized


def dedupe_key(entry):
    source = entry.get('source', '').strip().lower()
    title = normalized_text(entry.get('title', ''))
    link = normalize_link(entry.get('link', ''))
    return f'{source}|{title}|{link}'


# --- Deep extraction: fetch full article and extract real technical insights ---

def fetch_fulltext_via_jina(url, max_chars=4000):
    """Use jina.ai reader to fetch article body as markdown, with aggressive noise filtering."""
    try:
        jina_url = 'https://r.jina.ai/' + url
        headers = {**UA, 'Accept': 'text/markdown'}
        req = urllib.request.Request(jina_url, headers=headers)
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode('utf-8', 'ignore')
        lines = raw.splitlines()

        content_start = 0
        for i, ln in enumerate(lines):
            s = ln.strip().lower()
            if any(s.startswith(m) for m in ['tldr', '## introduction', '## overview', '## abstract',
                                              'this post shows', 'this article', 'in this post', 'in this article']):
                content_start = i
                break
        if content_start == 0:
            for i, ln in enumerate(lines):
                s = ln.strip()
                if len(s) > 100 and not re.search(r'portswigger|burp suite|!\[image|^\[|^\*\s*\[', s, re.I):
                    content_start = i
                    break

        nav_noise = re.compile(
            r'portswigger\.net/(users|customers|about|blog|support|solutions|downloads|content|kb)|'
            r'Burp Suite|burpsuite|Download.*Burp|enterprise-enabled|vulnerability scanner|'
            r'share\?url=|twitter\.com/share|whatsapp\.com|reddit\.com/submit|linkedin\.com/sharing|'
            r'View all solutions|Product comparison|Support Center|Get help and advice|'
            r'subscribe|newsletter|cookie|privacy policy', re.I)

        useful = []
        for ln in lines[content_start:]:
            s = ln.strip()
            if not s or len(s) < 8:
                continue
            if s.startswith('Title:') or s.startswith('URL Source:') or s.startswith('Markdown Content:'):
                continue
            if nav_noise.search(s) and len(s) < 200:
                continue
            if re.match(r'^\s*!\[Image \d', s):
                continue
            if re.match(r'^\s*-\s*\[x\]', s):
                continue
            cleaned = re.sub(r'!\[[^\]]*\]\([^)]+\)', '', s)
            cleaned = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', cleaned)
            cleaned = cleaned.strip()
            if cleaned and len(cleaned) > 5:
                useful.append(cleaned)

        body = '\n'.join(useful)
        return body[:max_chars]
    except Exception as e:
        print(f'[WARN] jina fetch failed for {url}: {e}')
        return ''


def extract_key_technical_points(title, fulltext, vuln_type):
    """Extract real technical points from full article text instead of placeholder."""
    if not fulltext or len(fulltext) < 100:
        return ''

    text_lower = fulltext.lower()
    points = []

    vuln_patterns = {
        'XSS': [
            (r'(?:payload|vector)[:\s]*[`"]?([^`"\n]{10,80})', 'Payload'),
            (r'(?:bypass|绕过|bypass\s+(?:waf|csp|filter))[:\s]*([^\n]{10,120})', '绕过方式'),
            (r'(?:context|上下文)[:\s]*([^\n]{10,80})', '注入上下文'),
        ],
        'RCE': [
            (r'(?:CVE-\d{4}-\d+)', 'CVE编号'),
            (r'(?:affected|影响|version)[:\s]*([^\n]{5,80})', '影响版本'),
            (r'(?:trigger|触发|entry\s*point)[:\s]*([^\n]{10,120})', '触发入口'),
            (r'(?:payload|命令|command)[:\s]*[`"]?([^`"\n]{10,120})', '利用命令'),
        ],
        '认证 / 授权': [
            (r'(?:bypass|绕过|bypass\s+(?:auth|saml|oauth))[:\s]*([^\n]{10,120})', '绕过方式'),
            (r'(?:parser|解析)[:\s]*([^\n]{10,120})', '解析差异'),
            (r'(?:signature|签名|assertion|断言)[:\s]*([^\n]{10,120})', '签名/断言处理'),
        ],
        '文件上传': [
            (r'(?:extension|扩展名|mime|content.type)[:\s]*([^\n]{10,100})', '校验绕过'),
            (r'(?:shell|webshell|执行)[:\s]*([^\n]{10,100})', '执行方式'),
        ],
        'SQL 注入': [
            (r'(?:payload|注入点)[:\s]*[`"]?([^`"\n]{10,120})', 'Payload'),
            (r'(?:union|blind|time.based|报错|error.based)[^\n]{0,80}', '注入类型'),
        ],
        'SSRF': [
            (r'(?:internal|内网|redirect|重定向)[:\s]*([^\n]{10,100})', '利用路径'),
            (r'(?:bypass|绕过|filter)[:\s]*([^\n]{10,100})', '过滤绕过'),
        ],
    }

    cve_matches = re.findall(r'CVE-\d{4}-\d{4,}', fulltext)
    if cve_matches:
        points.append(f'涉及CVE: {", ".join(set(cve_matches[:3]))}')

    version_match = re.search(r'(?:affected|版本|version)[s:\s]*([^\n]{5,60})', fulltext, re.I)
    if version_match:
        points.append(f'影响范围: {clean_text(version_match.group(1))[:80]}')

    specific_patterns = vuln_patterns.get(vuln_type, [])
    for pattern, label in specific_patterns:
        m = re.search(pattern, fulltext, re.I)
        if m:
            extracted = clean_text(m.group(0) if not m.groups() else m.group(1))[:100]
            if len(extracted) > 10:
                points.append(f'{label}: {extracted}')

    code_blocks = re.findall(r'```[^\n]*\n(.*?)```', fulltext, re.S)
    tool_names = set()
    for block in code_blocks[:5]:
        for tool in ['curl', 'wget', 'nmap', 'sqlmap', 'burp', 'nuclei', 'ffuf', 'httpx', 'subfinder', 'dirsearch', 'gobuster', 'hydra', 'john', 'hashcat', 'msfconsole', 'python', 'ruby', 'go run']:
            if tool in block.lower():
                tool_names.add(tool)
    if tool_names:
        points.append(f'使用工具: {", ".join(sorted(tool_names)[:5])}')

    step_patterns = [
        r'(?:step\s*\d|步骤\s*\d|first|then|next|finally)[:\s]*([^\n]{15,120})',
    ]
    steps_found = []
    for pat in step_patterns:
        for m in re.finditer(pat, fulltext, re.I):
            step_text = clean_text(m.group(0))[:100]
            if step_text and step_text not in steps_found:
                steps_found.append(step_text)
    if steps_found:
        points.append(f'关键步骤: {"; ".join(steps_found[:3])}')

    key_sentences = []
    for sentence in re.split(r'[.。!！?\n]', fulltext):
        s = sentence.strip()
        if len(s) < 20 or len(s) > 200:
            continue
        s_lower = s.lower()
        if any(kw in s_lower for kw in ['vulnerability', 'exploit', 'bypass', 'injection', 'payload', 'attack', '漏洞', '利用', '绕过', '注入', 'root cause', 'impact', 'prerequisite']):
            key_sentences.append(clean_text(s)[:120])
            if len(key_sentences) >= 3:
                break
    if key_sentences and len(points) < 4:
        points.append(f'核心洞察: {"; ".join(key_sentences[:2])}')

    if not points:
        paragraphs = [p.strip() for p in fulltext.split('\n\n') if len(p.strip()) > 50]
        if paragraphs:
            summary_text = clean_text(paragraphs[0])[:200]
            return f'正文摘要: {summary_text}'
        return ''

    return '; '.join(points[:5])


def deep_extract_for_entry(entry, vuln_type):
    """Fetch fulltext and extract real insights for a single high-value entry."""
    link = entry.get('link', '').strip()
    title = entry.get('title', '').strip()
    source = entry.get('source', '')

    if source == 'YouTube':
        try:
            out = subprocess.check_output(
                ['yt-dlp', '--write-auto-sub', '--sub-lang', 'en', '--skip-download',
                 '--print', 'subtitle:en', link],
                text=True, timeout=30, stderr=subprocess.DEVNULL
            )
            if out.strip():
                return extract_key_technical_points(title, out[:3000], vuln_type)
        except Exception:
            pass
        return ''

    if not link:
        return ''

    fulltext = fetch_fulltext_via_jina(link)
    if fulltext:
        return extract_key_technical_points(title, fulltext, vuln_type)

    return ''


# --- Source fetchers (unchanged logic) ---

def parse_rss(feed_url, source_name, limit=5):
    items = []
    try:
        xml_text = fetch_text(feed_url, headers=UA)
        root = ET.fromstring(xml_text)
        for item in root.findall('.//item')[:limit]:
            title = clean_text(item.findtext('title') or '')
            link = (item.findtext('link') or '').strip()
            desc = clean_text(item.findtext('description') or '')[:320]
            pub = (item.findtext('pubDate') or '').strip()
            if title and link:
                items.append({'title': title, 'link': link, 'source': source_name, 'author': '', 'published': pub, 'summary': desc, 'stars': 0})
    except Exception as e:
        print(f'[WARN] RSS抓取失败 {source_name}: {e}')
    return items


def github_candidates(limit_per_query=5):
    queries = [
        'security poc language:python',
        'vulnerability research language:python',
        'bug bounty tool language:python',
        'security advisory exploit language:python',
        'web security research language:python',
    ]
    items = []
    for q in queries:
        try:
            out = subprocess.check_output([
                'gh', 'search', 'repos', q,
                '--limit', str(limit_per_query),
                '--json', 'name,url,description,updatedAt,stargazersCount'
            ], text=True)
            for row in json.loads(out):
                title = clean_text(row.get('name', ''))
                summary = clean_summary(row.get('description', '') or '', title)
                items.append({
                    'title': title,
                    'link': row.get('url', ''),
                    'source': 'GitHub',
                    'author': '',
                    'published': row.get('updatedAt', ''),
                    'summary': summary,
                    'stars': row.get('stargazersCount', 0),
                })
        except Exception as e:
            print(f'[WARN] GitHub抓取失败 {q}: {e}')
    return items


def youtube_candidates(limit=3):
    queries = ['web security poc', 'oauth security testing', 'bug bounty walkthrough', 'rce exploit poc']
    items = []
    for q in queries:
        try:
            out = subprocess.check_output(['yt-dlp', f'ytsearch{limit}:{q}', '--flat-playlist', '--dump-json'], text=True)
            for line in out.splitlines():
                if not line.strip():
                    continue
                row = json.loads(line)
                title = row.get('title', '')
                items.append({
                    'title': title,
                    'link': row.get('url', '') or row.get('webpage_url', ''),
                    'source': 'YouTube',
                    'author': row.get('channel') or row.get('uploader') or '',
                    'published': '',
                    'summary': f"频道: {row.get('channel') or row.get('uploader') or ''}; 时长: {row.get('duration_string') or ''}",
                    'stars': 0,
                })
        except Exception as e:
            print(f'[WARN] YouTube抓取失败 {q}: {e}')
    return items


def medium_candidates(limit_per_tag=4):
    tags = ['bug-bounty', 'web-security', 'cybersecurity', 'infosec']
    items = []
    for tag in tags:
        try:
            feed = f'https://medium.com/feed/tag/{quote(tag)}'
            xml_text = fetch_text(feed, headers=UA)
            root = ET.fromstring(xml_text)
            for item in root.findall('.//item')[:limit_per_tag]:
                title = clean_text(item.findtext('title') or '')
                link = (item.findtext('link') or '').strip()
                creator = ''
                for child in item:
                    if child.tag.endswith('creator') and child.text:
                        creator = child.text.strip()
                        break
                desc = clean_summary(item.findtext('description') or '', title)[:320]
                pub = (item.findtext('pubDate') or '').strip()
                if title and link:
                    items.append({'title': title, 'link': link, 'source': 'Medium', 'author': creator, 'published': pub, 'summary': desc, 'stars': 0})
        except Exception as e:
            print(f'[WARN] Medium抓取失败 {tag}: {e}')
    return items


def jina_read(url):
    try:
        jurl = 'https://r.jina.ai/http://' + url.replace('https://', '').replace('http://', '')
        return fetch_text(jurl, headers=UA)
    except Exception:
        return ''


def xianzhi_candidates(limit=8):
    items = []
    try:
        html_text = fetch_text('https://xz.aliyun.com/news?cate_id=24')
        urls = re.findall(r'href="(https://xz\.aliyun\.com/news/\d+)"', html_text)
        seen = []
        for u in urls:
            if u not in seen:
                seen.append(u)
        for u in seen[:limit]:
            md = jina_read(u)
            if not md:
                continue
            title = ''
            summary = ''
            pub = ''
            m = re.search(r'Title:\s*(.+)', md)
            if m:
                title = clean_text(m.group(1))
            body_lines = [ln.strip() for ln in md.splitlines() if ln.strip()]
            useful = []
            for ln in body_lines:
                if ln.startswith('Title:') or ln.startswith('URL Source:') or ln.startswith('Markdown Content:'):
                    continue
                if len(ln) < 8:
                    continue
                if title and clean_text(ln).lower() == title.lower():
                    continue
                useful.append(ln)
            if useful:
                summary = clean_summary(' '.join(useful[:4]), title)
            pm = re.search(r'(20\d{2}-\d{2}-\d{2}[^\n]*)', md)
            if pm:
                pub = pm.group(1).strip()
            if title:
                items.append({'title': title, 'link': u, 'source': '先知社区', 'author': '', 'published': pub, 'summary': summary or '中文安全社区文章。', 'stars': 0})
    except Exception as e:
        print(f'[WARN] 先知抓取失败: {e}')
    return items


def classify(text):
    t = normalized_text(text)
    best = ('工具与自动化', '漏洞研究 / 工具')
    best_score = 0
    for category, vuln_type, keys, weight in CLASSIFY_RULES:
        hits = keyword_hits(t, keys)
        score = hits * weight
        if score > best_score:
            best = (category, vuln_type)
            best_score = score
    if best_score:
        return best
    return ('工具与自动化', '漏洞研究 / 工具')


def github_quality_gate(entry):
    title = entry.get('title', '')
    summary = entry.get('summary', '')
    stars = int(entry.get('stars', 0) or 0)
    text = normalized_text(title, summary)
    title_text = normalized_text(title)
    if any(contains_keyword(text, bad) for bad in GITHUB_NEGATIVE_KEYS):
        return False
    if title_text in GENERIC_GITHUB_TITLES:
        return False
    if any(pat in text for pat in GENERIC_GITHUB_PATTERNS):
        return False
    strong_hits = keyword_hits(text, GITHUB_STRONG_KEYS)
    context_hits = keyword_hits(text, GITHUB_CONTEXT_KEYS)
    if strong_hits >= 1:
        return True
    if context_hits >= 2 and stars >= 200 and any(contains_keyword(text, k) for k in ['tool', 'framework', 'scanner', 'fuzzer', 'suite']):
        return True
    return False


def relevance_score(entry):
    t = normalized_text(entry.get('title', ''), entry.get('summary', ''))
    source = entry.get('source','')
    score = 0
    for k in RELEVANT_KEYS:
        if contains_keyword(t, k):
            score += 3
    for k in NEGATIVE_KEYS:
        if contains_keyword(t, k.lower()):
            score -= 6
    if source == 'GitHub':
        score += min(int(entry.get('stars', 0) / 300), 8)
        if not github_quality_gate(entry):
            score -= 12
    if entry.get('source') in {'PortSwigger Research', 'Project Zero RSS'}:
        score += 6
    if entry.get('source') == 'Medium':
        score += 2
    if entry.get('source') == '先知社区':
        score += 2
    return score


def entry_priority(entry):
    source = entry.get('source', '')
    text = normalized_text(entry.get('title', ''), entry.get('summary', ''))
    source_bonus = {
        'PortSwigger Research': 10,
        'Project Zero RSS': 10,
        '先知社区': 4,
        'Medium': 2,
        'GitHub': 1,
        'YouTube': 0,
    }.get(source, 0)
    quality_bonus = 0
    if any(contains_keyword(text, k) for k in ['cve', 'poc', 'exploit', 'auth bypass', 'oauth', 'jwt', 'saml', 'ssrf', 'xss', 'sqli', 'sql injection', 'rce', 'file upload', 'rate limit']):
        quality_bonus += 4
    if any(contains_keyword(text, k) for k in ['beginners', 'beginner', 'complete guide', 'call for nominations', 'nominations open', 'voting is live']):
        quality_bonus -= 6
    if source == 'PortSwigger Research' and contains_keyword(text, 'call for nominations'):
        quality_bonus -= 8
    return relevance_score(entry) + source_bonus + quality_bonus


def credibility(source, title, summary, stars=0):
    if source in {'PortSwigger Research', 'Project Zero RSS'}:
        return '高'
    if source == 'GitHub' and stars >= 500:
        return '高'
    if source == '先知社区' and not any(k in title for k in NEGATIVE_KEYS):
        return '中'
    if source in {'Medium', 'YouTube', 'GitHub'}:
        return '中'
    return '中'


def worth_repro(title, summary):
    t = normalized_text(title, summary)
    return '是' if any(contains_keyword(t, k) for k in ['poc', 'proof of concept', 'exploit', 'walkthrough', 'lab', 'rce', 'ssrf', 'upload', 'uploads', 'oauth', 'jwt', 'xss', 'sqli', 'saml', 'cve', 'rate limit', 'auth bypass']) else '否'


def worth_memory(source, cred, title, summary, stars=0):
    t = normalized_text(title, summary)
    if cred == '高':
        return '是'
    if source == 'GitHub' and stars >= 1000:
        return '是'
    if any(contains_keyword(t, k) for k in ['methodology', 'research', 'exploit', 'advisory', 'walkthrough', 'oauth', 'rce', 'ssrf', 'poc']):
        return '是'
    return '否'


def worth_skills(source, cred, repro, memory, title, summary, category, vuln_type):
    t = normalized_text(title, summary)
    if memory != '是':
        return '否'
    if source in {'PortSwigger Research', 'Project Zero RSS'}:
        return '是'
    if cred == '高' and any(contains_keyword(t, k) for k in ['methodology', 'research', 'auth bypass', 'saml', 'oauth', 'jwt', 'rce', 'xss', 'ssrf', 'sqli', 'file upload', 'rate limit']):
        return '是'
    if repro == '是' and any(contains_keyword(t, k) for k in ['walkthrough', 'checklist', 'template', 'workflow', 'playbook']):
        return '是'
    if category == '认证 / 授权' and repro == '是':
        return '是'
    if vuln_type in {'文件上传', 'XSS', 'SQL 注入', '限流 / 业务逻辑'} and repro == '是' and cred in {'高', '中'}:
        return '是'
    return '否'


def refinement_value(source, cred, repro, memory, text):
    reasons = []
    if source in {'PortSwigger Research', 'Project Zero RSS'}:
        reasons.append('原始研究来源可信，适合优先吸收方法论')
    elif cred == '高':
        reasons.append('来源可信度高，适合直接进入重点阅读')
    if repro == '是':
        reasons.append('可以较快转成实验或验证动作')
    if memory == '是':
        reasons.append('适合沉淀为长期记忆或检查清单')
    if any(contains_keyword(text, k) for k in ['cve', 'poc', 'exploit', 'auth bypass', 'rate limit']):
        reasons.append('标题里已经暴露出较明确的攻击面或利用链')
    return '；'.join(reasons[:3]) or '信息密度较高，值得做二次提炼。'


def refinement_focus(category, vuln_type, text):
    if category == '认证 / 授权':
        return '先抓认证边界、签名或令牌校验、解析差异，以及可绕过前提。'
    if vuln_type == 'XSS':
        return '先抓输入来源、反射或存储上下文、编码链与可触发面。'
    if vuln_type == '文件上传':
        return '先抓扩展名与 MIME 校验、处理链、落盘位置和执行条件。'
    if vuln_type == '限流 / 业务逻辑':
        return '先抓对象级限制、并发窗口、配额重置条件与实际业务影响。'
    if vuln_type in {'RCE', 'CVE / PoC'}:
        return '先抓受影响版本、触发入口、前置条件、验证命令与成功回显。'
    if vuln_type == '侦察 / Recon':
        return '先抓 JS 端点、参数字典、静态资源与可继续扩展的资产面。'
    return '先抓攻击面、约束边界、触发条件和最小复现路径。'


category_map = {
    '认证 / 授权': '认证 / 授权',
    'XSS': 'Web 漏洞',
    '文件上传': 'Web 漏洞',
    '限流 / 业务逻辑': 'Web 漏洞',
    'RCE': 'Web 漏洞',
    'CVE / PoC': '工具与自动化',
    '侦察 / Recon': '工具与自动化',
}


def refinement_action(source, vuln_type, text):
    if vuln_type == '限流 / 业务逻辑':
        return '写一个最小并发脚本，验证限制窗口、对象隔离和重置条件。'
    if vuln_type == '侦察 / Recon':
        return '从文中或目标 JS 资源提取端点，整理参数词典后验证可达性。'
    if source == 'YouTube':
        return '把视频里的关键步骤转成 3 到 5 步复现清单，再手动演练一次。'
    if category_map.get(vuln_type) == '认证 / 授权' or any(contains_keyword(text, k) for k in ['oauth', 'jwt', 'saml', 'auth bypass']):
        return '搭建最小认证场景，重点验证错误参数、签名校验或解析差异。'
    if vuln_type in {'RCE', 'CVE / PoC', '文件上传'}:
        return '拉起最小环境，按原文或 PoC 验证一次触发路径并记录版本与命令。'
    return '补读原文细节，整理成可执行步骤后做一次最小验证。'


def refinement_skill(vuln_type, category):
    if category == '认证 / 授权':
        return '可沉淀为 `认证绕过排查清单` 或 `SAML/OAuth 复现模板`。'
    if vuln_type == 'XSS':
        return '可沉淀为 `XSS 上下文判定与利用链模板`。'
    if vuln_type == '文件上传':
        return '可沉淀为 `文件上传验证矩阵`。'
    if vuln_type == '限流 / 业务逻辑':
        return '可沉淀为 `限流与业务逻辑漏洞验证清单`。'
    if vuln_type in {'RCE', 'CVE / PoC'}:
        return '可沉淀为 `PoC 复现记录模板`。'
    if vuln_type == '侦察 / Recon':
        return '可沉淀为 `JS 端点侦察流程`。'
    return '可沉淀为 `漏洞学习条目精炼模板`。'


# --- Main pipeline ---

source_groups = {
    'GitHub': github_candidates(5),
    'Medium': medium_candidates(4),
    'RSS': parse_rss('https://portswigger.net/research/rss', 'PortSwigger Research', 5) + parse_rss('https://googleprojectzero.blogspot.com/feeds/posts/default?alt=rss', 'Project Zero RSS', 5),
    'YouTube': youtube_candidates(3),
    '先知社区': xianzhi_candidates(8),
}

for key, bucket in source_groups.items():
    filtered = []
    seen = set()
    for item in bucket:
        link = item.get('link', '').strip()
        title = item.get('title', '').strip()
        unique_key = dedupe_key(item)
        if not link or not title or unique_key in seen:
            continue
        if any(bad in (title + ' ' + item.get('summary','')).lower() for bad in ['pocketpaw', 'comp_sci_sem_2', 'bee should be able to fly']):
            continue
        if key == 'GitHub' and not github_quality_gate(item):
            continue
        seen.add(unique_key)
        if relevance_score(item) < 1:
            continue
        filtered.append(item)
    filtered.sort(key=lambda x: (entry_priority(x), x.get('stars', 0)), reverse=True)
    source_groups[key] = filtered

merged = []
seen_links = set()
order = ['GitHub', 'Medium', 'RSS', 'YouTube', '先知社区']
while len(merged) < max_count:
    progressed = False
    for key in order:
        bucket = source_groups.get(key, [])
        while bucket:
            item = bucket.pop(0)
            unique_key = dedupe_key(item)
            if unique_key in seen_links:
                continue
            seen_links.add(unique_key)
            merged.append(item)
            progressed = True
            break
        if len(merged) >= max_count:
            break
    if not progressed:
        break

entries = sorted(merged[:max_count], key=lambda x: (entry_priority(x), x.get('stars', 0)), reverse=True)

# Phase 2: deep extraction for top N entries
print(f'[INFO] Starting deep extraction for top {DEEP_EXTRACT_TOP_N} entries...')
deep_insights = {}
for idx, entry in enumerate(entries[:DEEP_EXTRACT_TOP_N]):
    title = entry.get('title', '').strip()
    _, vuln_type = classify(f'{title} {entry.get("summary", "")}')
    print(f'[INFO] Deep extracting [{idx+1}/{DEEP_EXTRACT_TOP_N}]: {title[:60]}')
    try:
        insight = deep_extract_for_entry(entry, vuln_type)
        if insight and len(insight) > 20:
            deep_insights[idx] = insight
            print(f'[OK] Got {len(insight)} chars of insight')
        else:
            print(f'[WARN] Shallow or empty extraction')
    except Exception as e:
        print(f'[WARN] Deep extraction failed: {e}')
    time.sleep(1)

high_count = 0
repro_count = 0
memory_count = 0
skills_count = 0
lines = ['# 学习摘要', '', f'日期: {date_tag}', '', '## 今日学习概览', '']
entry_blocks = []
refined_entries = []
for idx, entry in enumerate(entries):
    title = entry.get('title', '').strip() or f'未命名条目 {idx+1}'
    link = entry.get('link', '').strip()
    source = entry.get('source', '').strip()
    author = entry.get('author', '').strip()
    published = entry.get('published', '').strip()
    summary = clean_summary(entry.get('summary', ''), title)[:180] or '值得进一步阅读和提炼的漏洞学习内容。'
    category, vuln_type = classify(f'{title} {summary}')
    cred = credibility(source, title, summary, entry.get('stars', 0))
    repro = worth_repro(title, summary)
    memory = worth_memory(source, cred, title, summary, entry.get('stars', 0))
    skills = worth_skills(source, cred, repro, memory, title, summary, category, vuln_type)
    if cred == '高': high_count += 1
    if repro == '是': repro_count += 1
    if memory == '是': memory_count += 1
    if skills == '是': skills_count += 1
    key_tool = title if source == 'GitHub' else ('yt-dlp' if source == 'YouTube' else '待提炼')

    key_tech = deep_insights.get(idx, '')
    if not key_tech:
        key_tech = f'待深度提炼（非 Top-{DEEP_EXTRACT_TOP_N} 优先级条目，下次运行时若优先级提升将自动提炼）。'

    refined_entries.append({
        'title': title,
        'source': source,
        'category': category,
        'vuln_type': vuln_type,
        'summary': summary,
        'cred': cred,
        'repro': repro,
        'memory': memory,
        'skills': skills,
        'priority': entry_priority(entry),
        'text': normalized_text(title, summary),
        'deep_insight': deep_insights.get(idx, ''),
    })
    entry_blocks.extend([
        f'## 条目 {idx+1}', '',
        f'- 标题: {title}',
        f'- 链接: {link}',
        f'- 来源平台: {source}',
        f'- 作者 / 发布者: {author}',
        f'- 发布时间: {published}',
        f'- 主题分类: {category}',
        f'- 漏洞类型 / 研究方向: {vuln_type}',
        f'- 核心思路: {summary}',
        f'- 关键技术点: {key_tech}',
        f'- 关键工具 / 命令 / 项目: {key_tool}',
        f'- 是否值得复现: {repro}',
        f'- 是否值得写入长期记忆: {memory}',
        f'- 是否值得提升到 skills/: {skills}',
        f'- 可信度等级: {cred}', '',
    ])

deep_count = len(deep_insights)
lines.extend([
    f'- 学习条目数: {len(entries)}',
    f'- 深度提炼条目数: {deep_count}',
    f'- 高可信度条目数: {high_count}',
    f'- 值得复现条目数: {repro_count}',
    f'- 值得写入长期记忆条目数: {memory_count}',
    f'- 值得提升到 skills/ 条目数: {skills_count}', '',
])
lines.extend(entry_blocks)
refined_candidates = [item for item in refined_entries if item['repro'] == '是' or item['memory'] == '是']
skills_candidates = [item for item in refined_entries if item['skills'] == '是']
refined_candidates.sort(key=lambda x: x['priority'], reverse=True)
if refined_candidates:
    lines.extend(['## 高价值条目二次精炼', ''])
    for idx, item in enumerate(refined_candidates[:5], 1):
        deep_note = item.get('deep_insight', '')
        deep_section = f'\n- 深度提炼结果: {deep_note}' if deep_note else ''
        lines.extend([
            f'### 精炼 {idx}: {item["title"]}',
            f'- 为什么值得看: {refinement_value(item["source"], item["cred"], item["repro"], item["memory"], item["text"])}',
            f'- 阅读时先抓什么: {refinement_focus(item["category"], item["vuln_type"], item["text"])}',
            f'- 建议下一步动作: {refinement_action(item["source"], item["vuln_type"], item["text"])}',
            f'- 可沉淀为: {refinement_skill(item["vuln_type"], item["category"])}',
        ])
        if deep_note:
            lines.append(f'- 深度提炼结果: {deep_note}')
        lines.append('')
if skills_candidates:
    skills_candidates.sort(key=lambda x: x['priority'], reverse=True)
    lines.extend(['## 值得提升到 skills/ 的候选', ''])
    for idx, item in enumerate(skills_candidates[:5], 1):
        lines.extend([
            f'### 候选 {idx}: {item["title"]}',
            f'- 候选理由: {refinement_value(item["source"], item["cred"], item["repro"], item["memory"], item["text"])}',
            f'- 建议沉淀方向: {refinement_skill(item["vuln_type"], item["category"])}',
            ''
        ])
shortage = f'可稳定抓取的高价值来源共 {len(entries)} 条，少于目标下限 {min_count} 条，原因是当前仅启用 GitHub / Medium / RSS / YouTube / 先知社区 这五类稳定来源。' if len(entries) < min_count else '已达到当日学习数量目标，并保持了多来源分布。'
lines.extend([
    '## 今日结论', '',
    f'- 今天深度提炼了 {deep_count} 条高优先级条目的正文关键技术点。',
    '- 今天新学到的方法论: 多来源并行抓取、相关性评分、去重和分层筛选可以稳定形成漏洞学习输入。',
    '- 今天发现的新工具: GitHub 仓库、PortSwigger/Project Zero RSS 和 YouTube 字幕搜索是高性价比来源。',
    '- 今天值得后续跟进的方向: 认证授权、PoC/Exp、漏洞研究工具链、中文安全社区高质量文章。',
    f'- 今天适合提升到 skills/ 的内容: 已筛出 {skills_count} 条候选，可优先看 `值得提升到 skills/ 的候选` 区块。',
    f'- 今天适合写入长期记忆的内容: 标记为"是"的 {memory_count} 条条目。',
    f'- 说明: {shortage}', ''
])

with open(outfile, 'w', encoding='utf-8') as f:
    f.write('\n'.join(lines))
print(f'[OK] 已生成学习摘要: {outfile}')
print(f'[OK] 条目数: {len(entries)} | 深度提炼: {deep_count} | 高可信度: {high_count} | 值得复现: {repro_count} | 长期记忆: {memory_count}')
PY
