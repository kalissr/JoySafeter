#!/usr/bin/env bash
# whitebox-evidence-cards.sh — 生成白盒 source->sink 证据卡片骨架
# 目标：从源码中抽取可控输入和危险调用候选，生成 SUSPECTED / INFO 级证据卡片，供人工补链。
set -euo pipefail

VERSION="1.0.0"
TARGET_PATH=""
OUTDIR=""
MAX_CARDS=120

usage() {
  cat <<USAGE
whitebox-evidence-cards v${VERSION} — 白盒证据卡片生成器

用法:
  $0 -p <source_dir> [-o <outdir>] [--max-cards 120]

选项:
  -p, --path       源码目录或单文件（必填）
  -o, --outdir     输出目录（默认: /root/.openclaw/workspace/memory/runtime）
  --max-cards      最多输出卡片数（默认 120）
  -h, --help       显示帮助
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--path) TARGET_PATH="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    --max-cards) MAX_CARDS="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$TARGET_PATH" ]] || { echo "[ERROR] 必须指定 -p/--path"; exit 1; }
[[ -e "$TARGET_PATH" ]] || { echo "[ERROR] 路径不存在: $TARGET_PATH"; exit 1; }
OUTDIR="${OUTDIR:-/root/.openclaw/workspace/memory/runtime}"
mkdir -p "$OUTDIR"

python3 - "$TARGET_PATH" "$OUTDIR" "$MAX_CARDS" << 'PY'
from __future__ import annotations
import json
import re
import sys
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

scan_path = Path(sys.argv[1]).resolve()
outdir = Path(sys.argv[2]).resolve()
max_cards = int(sys.argv[3])
outdir.mkdir(parents=True, exist_ok=True)
ts = datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')
report_md = outdir / f'whitebox-evidence-cards-{ts}.md'
report_json = outdir / f'whitebox-evidence-cards-{ts}.json'
summary_json = outdir / 'whitebox-evidence-cards-latest.json'
now = datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M UTC')

ALLOWED_EXTS = {'.java', '.kt', '.go', '.py', '.js', '.ts', '.tsx', '.php'}
SKIP_DIRS = {'.git', 'node_modules', 'vendor', 'dist', 'build', 'target', '.next', '__pycache__', '.idea', '.vscode'}

SOURCE_PATTERNS = [
    ('query-param', re.compile(r'getParameter\(|request\.args|get\(".+"\)|req\.(query|params|body|headers)|ctx\.(Query|Param|PostForm|BindJSON)|\$_(GET|POST|REQUEST|COOKIE|FILES)')),
    ('path-param', re.compile(r'@PathVariable|req\.params|ctx\.Param\(|path\[')),
    ('request-body', re.compile(r'@RequestBody|BindJSON\(|request\.json|req\.body|json\.NewDecoder\(.+Decode\(')),
    ('header', re.compile(r'getHeader\(|request\.headers|req\.headers|ctx\.GetHeader\(|\$_SERVER')),
    ('multipart-file', re.compile(r'getPart\(|MultipartFile|request\.files|req\.files|FormFile\(|\$_FILES')),
]

SINK_PATTERNS = [
    ('sql-injection', 'sql-exec', re.compile(r'createStatement\(|execute(Query|Update|LargeUpdate)\(|jdbcTemplate\.(query|update)\(|db\.(Query|Exec)\(|cursor\.execute\(|sequelize\.query\(|mysql\.query\('), 'P0/P1', '改为参数化查询，并对白名单字段做映射。'),
    ('deserialization', 'deserialize', re.compile(r'ObjectInputStream\(|readObject\(|pickle\.loads\(|yaml\.load\(|fastjson|ObjectMapper\(.+readValue\(|decode\('), 'P0', '禁用不可信反序列化；必要时加类型白名单和签名校验。'),
    ('xxe-xml', 'xml-parse', re.compile(r'DocumentBuilderFactory|SAXParserFactory|XMLInputFactory|TransformerFactory|xml\.etree|lxml|DOMParser|simplexml_load_string'), 'P0/P1', '在统一 XML 工厂禁用 DTD、外部实体和外部 schema。'),
    ('file-read-write', 'file-io', re.compile(r'File(Input|Output)Stream|Files\.(read|write)|new File\(|open\(|readFile\(|writeFile\(|fs\.(read|write)File|move_uploaded_file|fopen\('), 'P0/P1', '限制根目录、做路径规范化，并把上传目录设为不可执行。'),
    ('authz-unauth', 'authz-gap', re.compile(r'permitAll\(|@PermitAll|isAuthenticated\(|hasRole\(|authorizeRequests\(|SkipAuth|NoAuth|AllowAnonymous|checkAuth\('), 'P0', '把鉴权统一下沉到服务端入口，避免网关与业务判定不一致。'),
    ('ssrf', 'outbound-http', re.compile(r'http\.Get\(|requests\.(get|post)\(|axios\.(get|post)\(|fetch\(|openConnection\(|RestTemplate\(|WebClient\.'), 'P1', '对 URL、协议、最终 IP 做白名单校验，禁止访问内网和 metadata。'),
    ('xss', 'dangerous-render', re.compile(r'innerHTML\s*=|dangerouslySetInnerHTML|render_template_string\(|th:utext|v-html|document\.write\(|res\.send\(.*(req\.|request\.|params|query|body)|echo\s+\$(_GET|_POST|_REQUEST|_COOKIE)'), 'P1', '按输出上下文编码，禁止原样渲染不可信输入。'),
    ('rce-command', 'exec', re.compile(r'Runtime\.getRuntime\(\)\.exec|ProcessBuilder\(|os\.system\(|subprocess\.(Popen|run|call)\(|child_process\.(exec|spawn)\(|shell_exec\(|system\('), 'P0', '改为固定命令模板或白名单参数，禁止字符串拼接执行。'),
    ('template-injection', 'template-exec', re.compile(r'Jexl|SpelExpressionParser|Template\.render\(|eval\(|exec\(|ScriptEngineManager'), 'P0/P1', '避免动态模板/表达式执行，对可执行表达式做白名单约束。'),
]

FUNC_PATTERNS = [
    re.compile(r'\b(public|private|protected|static|func|def|function)\b.*\('),
    re.compile(r'@(Get|Post|Put|Delete|Request)Mapping'),
    re.compile(r'router\.(get|post|put|delete)\('),
]


def should_scan(path: Path) -> bool:
    if path.suffix.lower() not in ALLOWED_EXTS:
        return False
    if any(part in SKIP_DIRS for part in path.parts):
        return False
    return path.is_file()


def iter_files(root: Path):
    if root.is_file():
        if should_scan(root):
            yield root
        return
    for p in root.rglob('*'):
        if should_scan(p):
            yield p


def nearest_context(lines: list[str], idx: int) -> str:
    start = max(0, idx - 8)
    for i in range(idx, start - 1, -1):
        line = lines[i].strip()
        if any(p.search(line) for p in FUNC_PATTERNS):
            return line[:160]
    return lines[idx].strip()[:160]


def family_required_steps(family: str) -> list[str]:
    mapping = {
        'sql-injection': ['确认 SQL 字符串是否由可控输入拼接', '定位最终执行点是否为 Statement/Query 直传', '构造最小 payload 验证实际可注入性'],
        'deserialization': ['确认输入是否可由外部控制', '确认 readObject/load/decode 是否读取不可信数据', '验证 gadget 或危险类型是否可达'],
        'xxe-xml': ['确认 XML 内容是否外部可控', '确认解析器安全特性未禁用外部实体', '使用最小 XXE payload 验证实体解析行为'],
        'file-read-write': ['确认路径/文件名是否用户可控', '确认存在路径拼接或缺少根目录限制', '验证目录穿越或任意写入是否成立'],
        'authz-unauth': ['确认接口是否真实暴露给低权限或未认证用户', '确认鉴权逻辑是否仅在前端或网关生效', '验证同根因兄弟接口是否同样可绕过'],
        'ssrf': ['确认目标 URL 或 host 是否用户可控', '确认最终请求是否允许访问内网/metadata', '验证重定向、DNS 解析和协议限制'],
        'xss': ['确认输入是否进入 HTML/JS/URL/属性上下文', '确认输出前未做上下文编码或净化', '构造与上下文匹配的最小 payload 验证执行'],
        'rce-command': ['确认参数是否进入命令模板或执行器', '确认是否存在字符串拼接或危险解释器调用', '构造最小无害 payload 验证命令控制能力'],
        'template-injection': ['确认表达式或模板内容可被外部控制', '确认动态解析器/模板执行入口可达', '构造最小表达式验证执行能力'],
    }
    return mapping.get(family, ['确认 source 是否可控', '确认 transfer 逻辑', '确认 sink 是否真实可达'])

cards = []
files_scanned = 0
family_counts = defaultdict(int)

for file in iter_files(scan_path):
    files_scanned += 1
    try:
        text = file.read_text(encoding='utf-8', errors='ignore')
    except Exception:
        continue
    lines = text.splitlines()
    sources = []
    sinks = []
    for idx, line in enumerate(lines):
        for source_type, pattern in SOURCE_PATTERNS:
            if pattern.search(line):
                sources.append({
                    'line': idx + 1,
                    'type': source_type,
                    'snippet': line.strip()[:220],
                    'context': nearest_context(lines, idx),
                })
                break
        for family, sink_type, pattern, priority, fix_hint in SINK_PATTERNS:
            if pattern.search(line):
                sinks.append({
                    'line': idx + 1,
                    'family': family,
                    'sink_type': sink_type,
                    'priority_hint': priority,
                    'fix_hint': fix_hint,
                    'snippet': line.strip()[:220],
                    'context': nearest_context(lines, idx),
                })
                break
    if not sinks:
        continue

    grouped = {}
    for sink in sinks:
        key = (file.as_posix(), sink['family'], sink['context'])
        if key not in grouped:
            grouped[key] = {'sink': sink, 'sink_lines': [], 'source': None}
        grouped[key]['sink_lines'].append(sink['line'])

        same_context_sources = [s for s in sources if s['context'] == sink['context']]
        nearby_sources = [s for s in sources if abs(s['line'] - sink['line']) <= 80]
        chosen = same_context_sources[0] if same_context_sources else (nearby_sources[0] if nearby_sources else (sources[0] if sources else None))
        if chosen and grouped[key]['source'] is None:
            grouped[key]['source'] = chosen

    for (_, family, context), item in grouped.items():
        status = 'SUSPECTED' if item['source'] else 'INFO'
        sink = item['sink']
        family_counts[family] += 1
        cards.append({
            'family': family,
            'status': status,
            'priority_hint': sink['priority_hint'],
            'path': file.as_posix(),
            'context': context,
            'source': item['source'],
            'transfer': {
                'summary': '待人工补充参数如何从入口下沉到危险调用。',
                'candidate_scope': 'same-function' if item['source'] and item['source']['context'] == context else 'same-file',
            },
            'sink': {
                'line': sink['line'],
                'type': sink['sink_type'],
                'snippet': sink['snippet'],
                'lines': item['sink_lines'],
            },
            'affected_entries': [f"{file.as_posix()}:{line}" for line in item['sink_lines'][:8]],
            'fix_hint': sink['fix_hint'],
            'required_to_confirm': family_required_steps(family),
        })

family_order = ['sql-injection', 'deserialization', 'xxe-xml', 'file-read-write', 'authz-unauth', 'ssrf', 'xss', 'rce-command', 'template-injection']
priority_order = {'P0': 0, 'P0/P1': 1, 'P1': 2, 'P0/P1/P2': 3, 'P2': 4}

cards.sort(key=lambda c: (priority_order.get(c['priority_hint'], 9), family_order.index(c['family']) if c['family'] in family_order else 99, c['path']))
cards = cards[:max_cards]

payload = {
    'generated_at': now,
    'scan_path': scan_path.as_posix(),
    'files_scanned': files_scanned,
    'cards_generated': len(cards),
    'family_counts': dict(sorted(family_counts.items())),
    'cards': cards,
}
report_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
summary_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

family_title = {
    'sql-injection': 'SQL 注入',
    'deserialization': '反序列化',
    'xxe-xml': 'XXE / XML 注入',
    'file-read-write': '文件读写',
    'authz-unauth': '鉴权绕过 / 未授权',
    'ssrf': 'SSRF',
    'xss': 'XSS',
    'rce-command': 'RCE / 命令执行',
    'template-injection': '模板 / 表达式执行',
}

lines = [
    '# 白盒证据卡片骨架',
    '',
    f'> 生成时间: {now}',
    f'> 扫描路径: `{scan_path.as_posix()}`',
    f'> 扫描文件数: `{files_scanned}`',
    f'> 卡片数: `{len(cards)}`',
    '',
    '## 使用规则',
    '',
    '- 自动生成的卡片默认只表示“有潜在线索”。',
    '- `SUSPECTED` 表示已看到 source 候选和 sink 候选，但 transfer 还没补全。',
    '- `INFO` 表示只看到 sink 或风险设计点，尚未建立完整输入链。',
    '- 没有人工补齐 `source -> transfer -> sink` 前，禁止升级为 `CONFIRMED`。',
    '',
    '## 家族分布',
    '',
    '| 漏洞族 | 卡片数 |',
    '|-------|-------:|',
]
for family in family_order:
    count = family_counts.get(family, 0)
    if count:
        lines.append(f"| {family_title.get(family, family)} | {count} |")
if all(v == 0 for v in family_counts.values()):
    lines.append('| 无明显候选 | 0 |')

lines += ['', '## 证据卡片', '']

for idx, card in enumerate(cards, 1):
    lines += [f"### {idx}. {family_title.get(card['family'], card['family'])}", '']
    lines += [f"- 结论等级: `{card['status']}`", f"- 修复优先级建议: `{card['priority_hint']}`", f"- 文件: `{card['path']}`", f"- 上下文: `{card['context']}`", '']
    lines += ['**Source 候选**', '']
    if card['source']:
        s = card['source']
        lines += [f"- 类型: `{s['type']}`", f"- 位置: `{card['path']}:{s['line']}`", f"- 片段: `{s['snippet']}`", '']
    else:
        lines += ['- 未在同文件发现明显 source，需人工从入口继续向下追。', '']
    lines += ['**Transfer**', '', f"- 当前状态: {card['transfer']['summary']}", f"- 当前关联范围: `{card['transfer']['candidate_scope']}`", '']
    lines += ['**Sink 候选**', '', f"- 类型: `{card['sink']['type']}`", f"- 位置: `{card['path']}:{card['sink']['line']}`", f"- 片段: `{card['sink']['snippet']}`", '']
    lines += ['**升级到 CONFIRMED 前必须补齐**', '']
    for step in card['required_to_confirm']:
        lines.append(f"- [ ] {step}")
    lines += ['', '**最小改动修复建议**', '', f"- {card['fix_hint']}", '', '**影响入口 / 同根因线索**', '']
    for entry in card['affected_entries']:
        lines.append(f"- `{entry}`")
    lines.append('')

report_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(json.dumps({
    'generated_at': now,
    'scan_path': scan_path.as_posix(),
    'files_scanned': files_scanned,
    'cards_generated': len(cards),
    'report_md': report_md.as_posix(),
    'report_json': report_json.as_posix(),
}, ensure_ascii=False, indent=2))
PY
