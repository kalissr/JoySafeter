#!/bin/bash
# auth-regression.sh — API 认证回归候选生成器
# 目标：只生成“需要验证的候选”，不直接把 HTTP 返回当作漏洞结论
set +e
VERSION="2.0.0"
OUTDIR="/root/.openclaw/workspace/memory/auth"

usage() {
  cat <<EOF
auth-regression v${VERSION} — API 认证回归候选生成器

用法: auth-regression.sh -t <目标基址> [选项]

选项:
  -t, --target    目标基址 (必填，如 http://154.12.51.83:8080)
  -o, --outdir    输出目录 (默认: ${OUTDIR})
  -h, --help      显示帮助

说明:
  1. 本脚本不直接判定“存在漏洞”
  2. 本脚本输出结构化候选，供 triage-gate / policy-checker / visual-verify 使用
EOF
  exit 0
}

TARGET=""
while [[ $# -gt 0 ]]; do
  case $1 in
    -t|--target) TARGET="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

if [ -z "$TARGET" ]; then
  echo "[ERROR] 必须指定目标 (-t)"; usage
fi

TARGET="${TARGET%/}"
mkdir -p "$OUTDIR"
TIMESTAMP=$(date '+%Y%m%d_%H%M%S')
RESULT="$OUTDIR/auth_result_${TIMESTAMP}.txt"
JSON_OUT="$OUTDIR/auth_candidates_${TIMESTAMP}.json"
MD_OUT="$OUTDIR/auth_candidates_${TIMESTAMP}.md"
TMP_JSONL=$(mktemp)
PASS=0
FAIL=0
WARN=0
CANDIDATES=0

cleanup() {
  rm -f "$TMP_JSONL" /tmp/auth_body_$$ /tmp/auth_headers_$$
}
trap cleanup EXIT

log() { echo "$1" | tee -a "$RESULT"; }
record_candidate() {
  printf '%s\n' "$1" >> "$TMP_JSONL"
  CANDIDATES=$((CANDIDATES+1))
}

check_endpoint() {
  local path="$1"
  local method="$2"
  local expect="$3"
  local desc="$4"
  local url="${TARGET}${path}"
  local body=''
  local body_file="/tmp/auth_body_$$"
  local headers_file="/tmp/auth_headers_$$"
  local curl_fmt='%{http_code}\t%{redirect_url}\t%{content_type}\t%{size_download}'

  if [ "$method" = "POST" ]; then
    body='{"model":"gpt-4","messages":[{"role":"user","content":"test"}]}'
    meta=$(curl -sS -D "$headers_file" -o "$body_file" -w "$curl_fmt" \
      -X POST "$url" \
      -H "Content-Type: application/json" \
      -d "$body" --max-time 10 2>/dev/null || echo $'000\t\t\t0')
  else
    meta=$(curl -sS -D "$headers_file" -o "$body_file" -w "$curl_fmt" \
      "$url" --max-time 10 2>/dev/null || echo $'000\t\t\t0')
  fi

  response=$(printf '%s' "$meta" | awk -F '\t' '{print $1}')
  redirect_url=$(printf '%s' "$meta" | awk -F '\t' '{print $2}')
  content_type=$(printf '%s' "$meta" | awk -F '\t' '{print $3}')
  size_download=$(printf '%s' "$meta" | awk -F '\t' '{print $4}')
  body_preview=$(head -c 400 "$body_file" 2>/dev/null | tr '\n' ' ' | sed 's/[[:space:]]\+/ /g')
  location=$(grep -i '^Location:' "$headers_file" 2>/dev/null | head -1 | sed 's/^Location:[[:space:]]*//I' | tr -d '\r')

  status="PASS"
  icon="✅"
  candidate_reason=""
  sensitivity="low"

  login_hint=0
  echo "$body_preview $location $redirect_url" | grep -qiE 'login|sign.?in|auth|token|session|请登录|未登录' && login_hint=1
  sensitive_hint=0
  echo "$body_preview" | grep -qiE 'password|secret|private[_-]?key|access[_-]?token|refresh[_-]?token|api[_-]?key|authorization' && sensitive_hint=1
  admin_hint=0
  echo "$body_preview $path" | grep -qiE 'admin|dashboard|users|settings|config|permissions' && admin_hint=1
  public_meta_hint=0
  echo "$body_preview" | grep -qiE 'version|doc_url|site_name|registration_enabled|email_verify_enabled|invitation_code_enabled|turnstile_site_key' && public_meta_hint=1

  case "$expect" in
    REJECT)
      if [[ "$response" =~ ^(401|403|404|405)$ ]]; then
        PASS=$((PASS+1))
      elif [[ "$response" =~ ^30[1278]$ ]] && [[ "$login_hint" -eq 1 ]]; then
        PASS=$((PASS+1))
      elif [[ "$response" == "200" ]] && [[ "$login_hint" -eq 1 ]]; then
        WARN=$((WARN+1))
        status="CANDIDATE"
        icon="🟠"
        candidate_reason="HTTP 200 但内容疑似登录页/认证页，需要浏览器确认是否真的未授权访问"
        sensitivity="medium"
      elif [ "$response" = "000" ]; then
        WARN=$((WARN+1))
        status="SKIP"
        icon="⏭️"
      else
        FAIL=$((FAIL+1))
        status="CANDIDATE"
        icon="🔴"
        candidate_reason="受保护接口返回了意外状态，需要验证是否存在未授权访问或鉴权配置缺口"
        sensitivity="high"
      fi
      ;;
    PUBLIC)
      if [ "$response" = "200" ]; then
        PASS=$((PASS+1))
      elif [ "$response" = "000" ]; then
        WARN=$((WARN+1))
        status="SKIP"
        icon="⏭️"
      else
        WARN=$((WARN+1))
        status="INFO"
        icon="⚠️"
      fi
      ;;
    MINIMAL)
      if [ "$response" = "200" ]; then
        if [[ "$sensitive_hint" -eq 1 ]]; then
          FAIL=$((FAIL+1))
          status="CANDIDATE"
          icon="🔴"
          candidate_reason="公开接口疑似返回敏感字段，需要确认是否构成真实信息泄露"
          sensitivity="high"
        elif [[ "$public_meta_hint" -eq 1 ]]; then
          WARN=$((WARN+1))
          status="CANDIDATE"
          icon="🟡"
          candidate_reason="公开接口暴露元信息，需要结合安全模型判断是预期公开还是暴露过度"
          sensitivity="medium"
        else
          PASS=$((PASS+1))
        fi
      elif [[ "$response" =~ ^(401|403|404)$ ]]; then
        PASS=$((PASS+1))
      else
        WARN=$((WARN+1))
        status="CANDIDATE"
        icon="🟡"
        candidate_reason="最小公开接口返回异常，需要策略校验判断是否为预期行为"
        sensitivity="medium"
      fi
      ;;
  esac

  log "${icon} ${status} | ${method} ${path} | HTTP ${response} | 预期:${expect} | ${desc}"
  log "   响应片段: ${body_preview:0:160}"
  log ""

  if [[ "$status" == "CANDIDATE" ]]; then
    candidate_json=$(python3 - "$path" "$method" "$expect" "$desc" "$url" "$response" "$redirect_url" "$location" "$content_type" "$size_download" "$body_preview" "$candidate_reason" "$sensitivity" "$login_hint" "$sensitive_hint" "$admin_hint" "$public_meta_hint" <<'PY2'
import json, sys
path, method, expect, desc, url, response, redirect_url, location, content_type, size_download, body_preview, reason, sensitivity, login_hint, sensitive_hint, admin_hint, public_meta_hint = sys.argv[1:]
item = {
  'id': f"{method.lower()}:{path}",
  'path': path,
  'method': method,
  'expectation': expect,
  'description': desc,
  'url': url,
  'http_status': int(response) if response.isdigit() else 0,
  'redirect_url': redirect_url,
  'location': location,
  'content_type': content_type,
  'size_download': int(size_download) if size_download.isdigit() else 0,
  'body_preview': body_preview,
  'candidate_reason': reason,
  'sensitivity': sensitivity,
  'signals': {
    'login_hint': bool(int(login_hint)),
    'sensitive_hint': bool(int(sensitive_hint)),
    'admin_hint': bool(int(admin_hint)),
    'public_meta_hint': bool(int(public_meta_hint)),
  },
  'attacker_condition': {
    'network_position': 'external',
    'privilege_required': 'unauthenticated',
    'input_required': f'{method} {path}',
    'confidence': 'initial',
  },
  'server_condition': {
    'default_configuration_required': True,
    'plugin_or_feature_requirement': 'unknown',
    'notes': '需要 triage-gate / policy-checker 进一步判定服务端前置条件',
  },
  'security_impact': {
    'category': 'unknown',
    'confidentiality': 'unknown',
    'integrity': 'unknown',
    'availability': 'unknown',
    'notes': '需要补齐真实页面、权限边界和策略依据后再判定',
  },
  'next_actions': ['triage_gate', 'policy_check', 'visual_verify'],
}
print(json.dumps(item, ensure_ascii=False))
PY2
)
    record_candidate "$candidate_json"
  fi
}

log "=== API 认证回归候选生成 $(date '+%Y-%m-%d %H:%M:%S UTC') ==="
log "目标: $TARGET"
log ""

log "--- 模型接口 (应拒绝未认证访问) ---"
log ""
check_endpoint "/v1/models" "GET" "REJECT" "模型列表"
check_endpoint "/v1/chat/completions" "POST" "REJECT" "聊天补全"
check_endpoint "/v1/responses" "POST" "REJECT" "响应接口"
check_endpoint "/v1/messages" "POST" "REJECT" "消息接口"

log "--- 管理接口 (应拒绝未认证访问) ---"
log ""
check_endpoint "/api/v1/auth/me" "GET" "REJECT" "当前用户信息"
check_endpoint "/api/v1/admin/system/version" "GET" "REJECT" "系统版本"
check_endpoint "/api/v1/users" "GET" "REJECT" "用户列表"
check_endpoint "/api/v1/admin/config" "GET" "REJECT" "系统配置"

log "--- 公开接口 (允许访问但需最小暴露) ---"
log ""
check_endpoint "/api/v1/settings/public" "GET" "MINIMAL" "公开设置"
check_endpoint "/" "GET" "PUBLIC" "首页"
check_endpoint "/health" "GET" "PUBLIC" "健康检查"

python3 - "$TMP_JSONL" "$JSON_OUT" "$MD_OUT" "$TARGET" "$TIMESTAMP" "$PASS" "$FAIL" "$WARN" "$CANDIDATES" <<'PY2'
from pathlib import Path
import json
import sys
jsonl_path, json_out, md_out, target, ts, passed, failed, warned, candidates_count = sys.argv[1:]
items = []
path = Path(jsonl_path)
if path.exists():
    for line in path.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if line:
            items.append(json.loads(line))
summary = {
    'generated_at': ts,
    'target': target,
    'pass': int(passed),
    'fail': int(failed),
    'warn': int(warned),
    'candidate_count': int(candidates_count),
    'items': items,
}
Path(json_out).write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
lines = [
    '# 认证回归候选清单',
    '',
    f'> 目标: {target}',
    f'> 通过: {passed} | 失败: {failed} | 警告: {warned} | 候选: {candidates_count}',
    '',
    '说明: 本文件中的条目只是 **候选**，必须继续通过 triage-gate / policy-checker / visual-verify 才能升级为真实漏洞。',
    '',
]
if items:
    lines.append('| 路径 | 方法 | HTTP | 候选原因 | 下一步 |')
    lines.append('|------|------|------|----------|--------|')
    for item in items:
        lines.append(f"| `{item['path']}` | {item['method']} | {item['http_status']} | {item['candidate_reason']} | {', '.join(item['next_actions'])} |")
else:
    lines.append('- 当前未生成需要继续分诊的候选。')
Path(md_out).write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(f'[OK] 已生成: {json_out}')
print(f'[OK] 已生成: {md_out}')
PY2

log "=== 测试完成 ==="
log "通过: $PASS | 失败: $FAIL | 警告: $WARN | 候选: $CANDIDATES"
log "文本结果: $RESULT"
log "结构化候选: $JSON_OUT"
