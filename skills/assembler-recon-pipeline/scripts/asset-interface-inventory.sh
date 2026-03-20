#!/usr/bin/env bash
# asset-interface-inventory.sh — 接口资产清单
# 策略：先盘入口，不盲扫。在全局扫描之前，识别 servlet/service/portal 暴露面并建立接口清单。
# 用法:
#   asset-interface-inventory.sh -t <url>         单目标
#   asset-interface-inventory.sh -i <url_list>    批量目标
#   asset-interface-inventory.sh -t <url> --quick 快速模式（只探主框架指纹）
set -euo pipefail

VERSION="1.0.0"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
TARGET=""
INPUT_FILE=""
OUTDIR=""
QUICK_MODE=false
TIMEOUT=8
CONCURRENCY=30

usage() {
  cat <<USAGE
asset-interface-inventory v${VERSION} — 接口暴露面清单

用法:
  $0 -t <url> -o <outdir>
  $0 -i <url_file> -o <outdir> [--quick]

选项:
  -t, --target    单个目标 URL
  -i, --input     目标 URL 列表文件
  -o, --outdir    输出目录
  --quick         只探框架指纹，跳过完整路径矩阵
  --timeout       每个探针超时秒数（默认 8）
  --concurrency   httpx 并发数（默认 30）
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--target)      TARGET="$2"; shift 2 ;;
    -i|--input)       INPUT_FILE="$2"; shift 2 ;;
    -o|--outdir)      OUTDIR="$2"; shift 2 ;;
    --quick)          QUICK_MODE=true; shift ;;
    --timeout)        TIMEOUT="$2"; shift 2 ;;
    --concurrency)    CONCURRENCY="$2"; shift 2 ;;
    -h|--help)        usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[[ -n "$OUTDIR" ]] || { echo "[ERROR] 必须指定 -o"; exit 1; }
[[ -n "$TARGET" || -n "$INPUT_FILE" ]] || { echo "[ERROR] 必须指定 -t 或 -i"; exit 1; }
mkdir -p "$OUTDIR"
TS=$(date '+%Y%m%d_%H%M%S')
LOG="$OUTDIR/interface-inventory-${TS}.log"
PROBE_LIST="$OUTDIR/interface-probe-list-${TS}.txt"
RESULT_RAW="$OUTDIR/interface-probe-raw-${TS}.txt"
REPORT_MD="$OUTDIR/interface-inventory-${TS}.md"
REPORT_JSON="$OUTDIR/interface-inventory-${TS}.json"
INTERESTING="$OUTDIR/interface-interesting-${TS}.txt"

log() { echo "[$(date '+%H:%M:%S')] $1" | tee -a "$LOG"; }
log "asset-interface-inventory v${VERSION} — 接口暴露面清单"
log "输出目录: $OUTDIR"

# ────────────────────────────────────────────────
# 暴露面路径矩阵
# 分类: servlet | service | portal | actuator | debug | api
# ────────────────────────────────────────────────

# Java Servlet / 框架
SERVLET_PATHS=(
  "/servlet/"
  "/servlet/gateway"
  "/*.do"
  "/*.action"
  "/action/"
  "/struts/"
  "/s/"
  "/spring/"
  "/dispatcher"
  "/WEB-INF/"
  "/META-INF/"
  "/index.jsp"
  "/default.jsp"
)

# Java 应用服务器管理接口
APPSERVER_PATHS=(
  "/manager/"
  "/manager/html"
  "/manager/status"
  "/host-manager/"
  "/host-manager/html"
  "/jmx-console/"
  "/jmx-console/HtmlAdaptor"
  "/web-console/"
  "/web-console/Invoker"
  "/management/"
  "/management/subsystem/web"
  "/console/"
  "/console/login/LoginForm.jsp"
  "/ibm/console/"
  "/wls-management-services/"
  "/wls/management/"
  "/Autodiscover/"
  "/autodiscover/"
  "/EWS/"
  "/owa/"
)

# Spring Boot Actuator（高价值）
ACTUATOR_PATHS=(
  "/actuator"
  "/actuator/health"
  "/actuator/info"
  "/actuator/env"
  "/actuator/beans"
  "/actuator/mappings"
  "/actuator/httptrace"
  "/actuator/heapdump"
  "/actuator/logfile"
  "/actuator/metrics"
  "/actuator/trace"
  "/actuator/dump"
  "/actuator/refresh"
  "/actuator/shutdown"
  "/actuator/gateway/routes"
  "/monitor"
  "/health"
  "/info"
  "/metrics"
  "/trace"
  "/heapdump"
  "/logfile"
  "/env"
  "/beans"
  "/mappings"
)

# API / 服务层（微服务 / SOA / REST / GraphQL）
SERVICE_PATHS=(
  "/api"
  "/api/"
  "/api/v1"
  "/api/v2"
  "/api/v3"
  "/apis"
  "/rest"
  "/rpc"
  "/service"
  "/services"
  "/ws"
  "/wsdl"
  "/soap"
  "/graphql"
  "/graphiql"
  "/playground"
  "/grpc"
  "/proto"
  "/gateway"
  "/gateway/api"
  "/proxy"
  "/internal"
  "/internal/api"
  "/private"
  "/backend"
  "/integration"
  "/webhook"
  "/webhooks"
  "/callback"
  "/callbacks"
)

# API 文档 / OpenAPI / Swagger
APIDOC_PATHS=(
  "/swagger-ui.html"
  "/swagger-ui/"
  "/swagger-ui/index.html"
  "/swagger/"
  "/swagger.json"
  "/swagger.yaml"
  "/v1/api-docs"
  "/v2/api-docs"
  "/v3/api-docs"
  "/openapi.json"
  "/openapi.yaml"
  "/openapi/"
  "/api-docs"
  "/api-docs/"
  "/docs"
  "/docs/"
  "/redoc"
  "/apidoc"
  "/apidocs"
  "/api/swagger"
  "/api/docs"
)

# 管理 / 运营门户（portal）
PORTAL_PATHS=(
  "/admin"
  "/admin/"
  "/admin/login"
  "/admin/index"
  "/administrator"
  "/administrator/"
  "/manage"
  "/manage/"
  "/management"
  "/dashboard"
  "/dashboard/"
  "/backstage"
  "/ops"
  "/operations"
  "/portal"
  "/portal/"
  "/cp"
  "/cp/"
  "/controlpanel"
  "/panel"
  "/backend"
  "/cms"
  "/ams"
  "/erp"
  "/crm"
  "/staff"
  "/internal"
  "/secure"
  "/private"
  "/supervisor"
  "/superadmin"
  "/sysadmin"
)

# 认证 / SSO / OAuth
AUTH_PATHS=(
  "/login"
  "/signin"
  "/sso"
  "/sso/"
  "/oauth"
  "/oauth/"
  "/oauth2"
  "/oauth2/"
  "/auth"
  "/auth/"
  "/authenticate"
  "/saml"
  "/saml/"
  "/saml2"
  "/saml/metadata"
  "/saml/acs"
  "/IdP"
  "/idp"
  "/sp"
  "/cas"
  "/cas/"
  "/oidc"
  "/openid"
  "/well-known/openid-configuration"
  "/.well-known/openid-configuration"
  "/token"
  "/authorize"
  "/connect/authorize"
  "/connect/token"
  "/logout"
  "/signout"
  "/forgot"
  "/reset"
  "/password"
  "/register"
  "/signup"
)

# 文件操作（高价值）
UPLOAD_PATHS=(
  "/upload"
  "/upload/"
  "/uploads/"
  "/file"
  "/file/"
  "/files/"
  "/media"
  "/media/"
  "/static"
  "/assets"
  "/resources"
  "/download"
  "/export"
  "/import"
  "/attachment"
  "/attachments"
  "/avatar"
  "/avatars"
  "/image"
  "/images"
  "/document"
  "/documents"
  "/report"
  "/reports"
)

# 调试 / 探针 / 配置泄露（高危）
DEBUG_PATHS=(
  "/.env"
  "/.env.local"
  "/.env.dev"
  "/.env.prod"
  "/.git/"
  "/.git/config"
  "/.git/HEAD"
  "/.svn/"
  "/.svn/entries"
  "/.DS_Store"
  "/config"
  "/config/"
  "/conf"
  "/conf/"
  "/configuration"
  "/settings"
  "/setting"
  "/phpinfo.php"
  "/info.php"
  "/server-status"
  "/server-info"
  "/nginx_status"
  "/.htaccess"
  "/web.config"
  "/WEB-INF/web.xml"
  "/crossdomain.xml"
  "/robots.txt"
  "/sitemap.xml"
  "/.well-known/"
  "/debug"
  "/debug/"
  "/test"
  "/testing"
  "/dev"
)

# ────────────────────────────────────────────────
# 构建探针目标列表
# ────────────────────────────────────────────────

# 收集所有基础 URL
declare -a BASE_URLS=()
if [[ -n "$TARGET" ]]; then
  BASE_URLS+=("${TARGET%/}")
fi
if [[ -n "$INPUT_FILE" && -f "$INPUT_FILE" ]]; then
  while IFS= read -r line; do
    line="${line%%[[:space:]]*}"  # trim
    [[ -z "$line" ]] && continue
    # 取第一列（兼容 httpx 带状态码输出）
    url=$(echo "$line" | awk '{print $1}')
    [[ "$url" =~ ^https?:// ]] && BASE_URLS+=("${url%/}")
  done < "$INPUT_FILE"
fi

if [[ ${#BASE_URLS[@]} -eq 0 ]]; then
  log "[ERROR] 无有效目标 URL"
  exit 1
fi

log "基础目标数: ${#BASE_URLS[@]}"

# 根据模式选择路径集合
if [[ "$QUICK_MODE" = "true" ]]; then
  PATHS_TO_PROBE=( "${ACTUATOR_PATHS[@]}" "${APIDOC_PATHS[@]}" "${SERVICE_PATHS[@]:0:10}" "${PORTAL_PATHS[@]:0:8}" "${AUTH_PATHS[@]:0:8}" "${APPSERVER_PATHS[@]:0:8}" )
  log "模式: quick（框架指纹优先，共 ${#PATHS_TO_PROBE[@]} 路径）"
else
  PATHS_TO_PROBE=(
    "${SERVLET_PATHS[@]}"
    "${APPSERVER_PATHS[@]}"
    "${ACTUATOR_PATHS[@]}"
    "${SERVICE_PATHS[@]}"
    "${APIDOC_PATHS[@]}"
    "${PORTAL_PATHS[@]}"
    "${AUTH_PATHS[@]}"
    "${UPLOAD_PATHS[@]}"
    "${DEBUG_PATHS[@]}"
  )
  log "模式: full（完整矩阵，共 ${#PATHS_TO_PROBE[@]} 路径）"
fi

# 生成探针 URL 列表
> "$PROBE_LIST"
for base in "${BASE_URLS[@]}"; do
  for path in "${PATHS_TO_PROBE[@]}"; do
    echo "${base}${path}"
  done
done | sort -u >> "$PROBE_LIST"

PROBE_TOTAL=$(wc -l < "$PROBE_LIST")
log "探针总数: ${PROBE_TOTAL}"

# ────────────────────────────────────────────────
# httpx 探测（只看状态码，不跑扫描器）
# ────────────────────────────────────────────────

log "开始接口探测 (httpx)..."
if command -v httpx &>/dev/null; then
  httpx \
    -l "$PROBE_LIST" \
    -silent \
    -status-code \
    -content-length \
    -title \
    -server \
    -tech-detect \
    -follow-redirects \
    -max-redirects 3 \
    -timeout "$TIMEOUT" \
    -threads "$CONCURRENCY" \
    -no-color \
    -o "$RESULT_RAW" \
    2>>"$LOG" || true
else
  log "[WARN] httpx 不可用，回退到 curl 探测"
  > "$RESULT_RAW"
  while IFS= read -r probe_url; do
    status=$(curl -s -o /dev/null -w "%{http_code}" --max-time "$TIMEOUT" -L "$probe_url" 2>/dev/null || echo "000")
    if [[ "$status" != "000" && "$status" != "404" && "$status" != "400" ]]; then
      echo "${probe_url} [${status}]" >> "$RESULT_RAW"
    fi
  done < "$PROBE_LIST"
fi

HIT_COUNT=$(wc -l < "$RESULT_RAW" 2>/dev/null || echo 0)
log "探测完成: ${HIT_COUNT} 个响应"

# ────────────────────────────────────────────────
# 分析结果 — 按暴露面类型分类 + 优先级打标
# ────────────────────────────────────────────────

python3 - "$RESULT_RAW" "$REPORT_MD" "$REPORT_JSON" "$INTERESTING" "$QUICK_MODE" << 'PY'
import sys
import json
import re
from pathlib import Path
from datetime import datetime, timezone
from collections import defaultdict

result_raw, report_md, report_json, interesting_out, quick_mode = sys.argv[1:6]
now_str = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")

# 优先级规则：路径关键词 → (类型, 风险等级, 说明)
SURFACE_RULES = [
    # actuator / 内部探针 — 最高危
    (r"/(actuator|heapdump|env|beans|mappings|httptrace|logfile|trace|shutdown|dump|refresh)(/?$|/)", "actuator", "CRITICAL", "Spring Boot Actuator 内部接口，可能暴露环境变量/凭据/堆转储"),
    # 调试 / 配置泄露
    (r"/\.env|/\.git/|/phpinfo|/server-status|/server-info|/nginx_status|/web\.config|/WEB-INF/web\.xml|/crossdomain\.xml", "debug-leak", "CRITICAL", "配置/源码泄露风险"),
    # Swagger / API 文档
    (r"/(swagger|openapi|api-docs|redoc|apidoc)([-/.]|$)", "api-doc", "HIGH", "API 文档暴露，可枚举全部接口与参数"),
    (r"/graphi?ql|/playground", "graphql", "HIGH", "GraphQL 端点，可能开启内省查询"),
    # 管理 / 服务器控制台
    (r"/(manager|host-manager)/|/jmx-console|/web-console|/wls-management|/ibm/console|/console/login", "appserver-console", "CRITICAL", "应用服务器管理控制台（Tomcat/JBoss/WebLogic/WebSphere）"),
    # 门户 / 后台
    (r"/(admin|administrator|manage|management|dashboard|backstage|controlpanel|panel|cp|supervisor|superadmin|sysadmin)(/?$|/)", "portal", "HIGH", "管理后台入口"),
    # SSO / OAuth / SAML
    (r"/(sso|saml|saml2|oauth|oauth2|oidc|openid|idp|cas|connect)(/?$|/|\.)", "auth-sso", "HIGH", "SSO/OAuth/SAML 认证流程入口，关注参数绑定与回调逻辑"),
    # 认证相关
    (r"/(login|signin|authenticate|forgot|reset|password|register|signup|logout|signout)(/?$|/)", "auth", "MEDIUM", "认证入口，关注暴力破解防护与逻辑漏洞"),
    # API 服务层
    (r"/(api|apis|rest|rpc|service|services|gateway|proxy|internal|backend|integration)(/?$|/v[0-9]|/)", "api-service", "HIGH", "API/服务层入口，关注认证、参数校验、批量操作"),
    # Servlet / Java 框架
    (r"/(servlet|action|struts|spring|dispatcher)|\.do$|\.action$|\.jsp$", "servlet", "HIGH", "Java Servlet/MVC 框架入口，关注反序列化与框架 CVE"),
    # Webhook / 回调
    (r"/(webhook|webhooks|callback|callbacks)(/?$|/)", "webhook", "MEDIUM", "Webhook/回调接口，关注 SSRF 与未授权注册"),
    # 文件操作
    (r"/(upload|uploads|file|files|media|import|export|attachment|attachments|avatar|document|documents|report|reports)(/?$|/)", "file-op", "HIGH", "文件操作接口，关注上传绕过与路径穿越"),
    # 健康/状态（低危但信息价值高）
    (r"/(health|info|status|ping|metrics|monitor)(/?$)", "health-probe", "LOW", "健康/监控探针，可枚举服务信息"),
    # WebSocket
    (r"/(ws|wsdl|soap|websocket)(/?$|/)", "ws-soap", "MEDIUM", "WebSocket/SOAP 服务，关注消息注入与未授权访问"),
]

def classify(url: str):
    path = re.sub(r'^https?://[^/]+', '', url).split('?')[0]
    for pattern, surface_type, risk, desc in SURFACE_RULES:
        if re.search(pattern, path, re.I):
            return surface_type, risk, desc
    return "other", "INFO", "其他可访问路径"

# 解析 httpx 输出
entries = []
status_filter = {200, 201, 202, 204, 301, 302, 401, 403, 405, 500, 502, 503}

raw = Path(result_raw)
if raw.exists():
    for line in raw.read_text(errors='ignore').splitlines():
        line = line.strip()
        if not line:
            continue
        # httpx 格式: url [status] [length] [title] ...
        m = re.match(r'^(https?://\S+)', line)
        if not m:
            continue
        url = m.group(1)
        status_m = re.search(r'\[(\d{3})\]', line)
        status = int(status_m.group(1)) if status_m else 0
        if status not in status_filter and status != 0:
            continue
        surface_type, risk, desc = classify(url)
        title_m = re.search(r'\[([^\]]{3,80})\]', line[len(url):])
        title = title_m.group(1) if title_m else ""
        server_m = re.search(r'\[(nginx|apache|iis|tomcat|jetty|spring|gunicorn|caddy|lighttpd|openresty)[^\]]*\]', line, re.I)
        server = server_m.group(1) if server_m else ""
        entries.append({
            "url": url, "status": status, "title": title,
            "server": server, "surface_type": surface_type,
            "risk": risk, "desc": desc
        })

# 去重（按 URL）
seen_urls = set()
deduped = []
for e in entries:
    if e["url"] not in seen_urls:
        seen_urls.add(e["url"])
        deduped.append(e)

# 排序：风险级别 CRITICAL > HIGH > MEDIUM > LOW > INFO
risk_order = {"CRITICAL": 0, "HIGH": 1, "MEDIUM": 2, "LOW": 3, "INFO": 4}
deduped.sort(key=lambda x: (risk_order.get(x["risk"], 5), x["surface_type"], x["url"]))

# 按类型分组
by_type = defaultdict(list)
by_risk = defaultdict(list)
for e in deduped:
    by_type[e["surface_type"]].append(e)
    by_risk[e["risk"]].append(e)

# 高价值清单（CRITICAL + HIGH，状态非 404）
interesting = [e for e in deduped if e["risk"] in ("CRITICAL", "HIGH")]
Path(interesting_out).write_text("\n".join(e["url"] for e in interesting) + "\n", encoding="utf-8")

# JSON 报告
report = {
    "generated_at": now_str,
    "total_hits": len(deduped),
    "critical": len(by_risk["CRITICAL"]),
    "high": len(by_risk["HIGH"]),
    "medium": len(by_risk["MEDIUM"]),
    "low_info": len(by_risk["LOW"]) + len(by_risk["INFO"]),
    "surface_types": {k: len(v) for k, v in by_type.items()},
    "entries": deduped
}
Path(report_json).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

# Markdown 报告
RISK_EMOJI = {"CRITICAL": "🔴", "HIGH": "🟠", "MEDIUM": "🟡", "LOW": "🔵", "INFO": "⚪"}
TYPE_LABEL = {
    "actuator": "Spring Actuator", "debug-leak": "配置/源码泄露",
    "api-doc": "API 文档", "graphql": "GraphQL",
    "appserver-console": "应用服务器控制台", "portal": "管理门户",
    "auth-sso": "SSO/OAuth/SAML", "auth": "认证接口",
    "api-service": "API 服务层", "servlet": "Java Servlet/框架",
    "webhook": "Webhook/回调", "file-op": "文件操作",
    "health-probe": "健康/监控", "ws-soap": "WebSocket/SOAP", "other": "其他"
}

lines = [
    f"# 接口资产清单 (Interface Inventory)",
    f"",
    f"> 生成时间: {now_str}",
    f"",
    f"## 暴露面摘要",
    f"",
    f"| 风险等级 | 数量 |",
    f"|---------|------|",
    f"| 🔴 CRITICAL | {len(by_risk['CRITICAL'])} |",
    f"| 🟠 HIGH | {len(by_risk['HIGH'])} |",
    f"| 🟡 MEDIUM | {len(by_risk['MEDIUM'])} |",
    f"| 🔵 LOW / INFO | {len(by_risk['LOW']) + len(by_risk['INFO'])} |",
    f"| **合计** | **{len(deduped)}** |",
    f"",
    f"## 暴露面类型分布",
    f"",
    f"| 类型 | 数量 | 风险说明 |",
    f"|-----|------|---------|",
]
for surface_type in ["actuator", "appserver-console", "debug-leak", "api-doc", "graphql",
                     "portal", "auth-sso", "api-service", "servlet", "file-op",
                     "auth", "webhook", "health-probe", "ws-soap", "other"]:
    items = by_type.get(surface_type, [])
    if not items:
        continue
    label = TYPE_LABEL.get(surface_type, surface_type)
    risk = items[0]["risk"] if items else "INFO"
    emoji = RISK_EMOJI.get(risk, "")
    desc = items[0]["desc"] if items else ""
    lines.append(f"| {emoji} {label} | {len(items)} | {desc} |")

lines += ["", "## CRITICAL / HIGH 优先处理清单", ""]
if interesting:
    lines += [
        "| 风险 | 类型 | URL | 状态 | 说明 |",
        "|-----|------|-----|------|-----|",
    ]
    for e in interesting:
        emoji = RISK_EMOJI.get(e["risk"], "")
        label = TYPE_LABEL.get(e["surface_type"], e["surface_type"])
        lines.append(f"| {emoji}{e['risk']} | {label} | `{e['url']}` | {e['status']} | {e['desc']} |")
else:
    lines.append("_无 CRITICAL/HIGH 级别发现_")

lines += ["", "## 按类型详细清单", ""]
for surface_type in ["actuator", "appserver-console", "debug-leak", "api-doc", "graphql",
                     "portal", "auth-sso", "api-service", "servlet", "file-op",
                     "auth", "webhook", "health-probe", "ws-soap", "other"]:
    items = by_type.get(surface_type, [])
    if not items:
        continue
    label = TYPE_LABEL.get(surface_type, surface_type)
    risk = items[0]["risk"]
    emoji = RISK_EMOJI.get(risk, "")
    lines += [f"### {emoji} {label}", ""]
    lines += [
        "| URL | 状态 | Title | Server |",
        "|-----|------|-------|--------|",
    ]
    for e in items:
        lines.append(f"| `{e['url']}` | {e['status']} | {e['title'][:40] if e['title'] else '-'} | {e['server'] or '-'} |")
    lines.append("")

lines += [
    "## 下一步建议",
    "",
    "1. **CRITICAL 优先**: Actuator 环境变量泄露、服务器控制台、配置文件泄露 — 立即人工验证",
    "2. **API 文档暴露**: Swagger/OpenAPI 可直接枚举所有接口 — 用于构建精准测试目标清单",
    "3. **管理后台**: 确认是否有弱密码/默认凭据/未授权访问",
    "4. **SSO/OAuth**: 检查 redirect_uri 绑定、state 参数、token 泄露",
    "5. **文件操作接口**: 确认上传限制、路径穿越防护",
    "6. **Java Servlet/框架**: 对应 nuclei 模板专项扫描（Spring4Shell、Struts、Log4Shell）",
    "",
    "---",
    f"*由 asset-interface-inventory v{sys.argv[5] if len(sys.argv) > 5 else 'x'} 自动生成*"
]

Path(report_md).write_text("\n".join(lines), encoding="utf-8")
print(f"[REPORT] {report_md}")
print(f"[JSON]   {report_json}")
print(f"[HIGH+]  {interesting_out} ({len(interesting)} 条)")
PY

log "接口清单生成完成"
log "报告: $REPORT_MD"
log "高价值路径: $INTERESTING"

# 打印摘要
if command -v python3 &>/dev/null && [[ -f "$REPORT_JSON" ]]; then
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print(f'  CRITICAL: {d[\"critical\"]}  HIGH: {d[\"high\"]}  MEDIUM: {d[\"medium\"]}  LOW/INFO: {d[\"low_info\"]}  合计: {d[\"total_hits\"]}')
types = [f'{k}({v})' for k,v in d['surface_types'].items() if v > 0]
if types: print('  类型: ' + ', '.join(types))
" "$REPORT_JSON" 2>/dev/null || true
fi

echo "$REPORT_MD"
