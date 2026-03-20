#!/bin/bash
# recon-pipeline.sh — 一键侦察流水线 v1.8.0
# 策略: 先盘入口 → 接口清单 → 按暴露面精准扫描，不盲扫
set +e
VERSION="1.8.0"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPTS/lib/common.sh"
ensure_workspace_runtime "/root/.openclaw/workspace"
DATE_FMT=$(date '+%Y-%m-%d')
DATE_RAW=$(date '+%Y%m%d')
NAME=""
MODE=""
DOMAIN=""
TARGET=""
SELF_MODE=false
WORKSPACE_ID="${OPENCLAW_WORKSPACE_ID:-}"
SOURCE_REPO="${OPENCLAW_SOURCE_REPO:-}"
PASS=0
TOTAL=0
AUTH_STATE_FILE="${OPENCLAW_AUTH_STATE:-}"
COOKIE_VALUE="${OPENCLAW_COOKIE:-}"
COOKIE_FILE_PATH="${OPENCLAW_COOKIE_FILE:-}"
DEFAULT_AUTH_STATE="/root/.openclaw/workspace/memory/runtime/visual-auth-template.json"

usage() {
  cat <<USAGE
recon-pipeline v${VERSION} — 一键侦察流水线

用法:
  recon-pipeline.sh -d <域名>      域名模式(资产收集→扫描→知识反哺→报告→收尾检查)
  recon-pipeline.sh -t <URL>       URL模式(探测→扫描→认证回归→知识反哺→报告→收尾检查)
  recon-pipeline.sh --self         自身扫描模式(本地服务健康检查)
  recon-pipeline.sh --workspace-id my-run --source-repo /path/to/repo
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--domain) DOMAIN="$2"; shift 2 ;;
    -t|--target) TARGET="$2"; shift 2 ;;
    --self|self) SELF_MODE=true; shift ;;
    --workspace-id) WORKSPACE_ID="$2"; shift 2 ;;
    --source-repo) SOURCE_REPO="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

if [ "$SELF_MODE" = "true" ]; then
  MODE="self"
  NAME="self"
elif [ -n "$DOMAIN" ] && [ -n "$TARGET" ]; then
  echo "[ERROR] 不能同时指定 -d 和 -t"
  exit 1
elif [ -z "$DOMAIN" ] && [ -z "$TARGET" ]; then
  echo "[ERROR] 必须指定 -d 或 -t 或 --self"
  exit 1
elif [ -n "$DOMAIN" ]; then
  MODE="domain"
  NAME="$DOMAIN"
else
  MODE="url"
  TARGET="${TARGET%/}"
  NAME=$(echo "$TARGET" | sed 's|https\?://||;s|/.*||;s|:|-|g')
fi

TARGET_LABEL="${TARGET:-${DOMAIN:-self}}"
if [[ -z "$WORKSPACE_ID" ]]; then
  WORKSPACE_ID="$(workspace_slug "$MODE" "$NAME")"
fi
bash "$SCRIPTS/workspace-state.sh" init --workspace-id "$WORKSPACE_ID" --target "$TARGET_LABEL" --mode "$MODE" ${SOURCE_REPO:+--source-repo "$SOURCE_REPO"} >/dev/null
EXISTING_OUTDIR=$(python3 - "$SCRIPTS/workspace-state.sh" "$WORKSPACE_ID" <<'PY2'
import json, subprocess, sys
raw = subprocess.check_output([sys.argv[1], 'summary', '--workspace-id', sys.argv[2]], text=True)
state = json.loads(raw)
print(state.get('output_dir', ''))
PY2
)
OUTDIR="${EXISTING_OUTDIR:-}"
if [[ -z "$OUTDIR" ]]; then
  OUTDIR="/root/.openclaw/workspace/memory/recon/${DATE_FMT}/${NAME}"
  bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key output_dir --value "$OUTDIR" >/dev/null 2>&1 || true
fi
mkdir -p "$OUTDIR"
if [[ -z "$AUTH_STATE_FILE" && -f "$DEFAULT_AUTH_STATE" ]]; then
  AUTH_STATE_FILE="$DEFAULT_AUTH_STATE"
fi
VERIFY_AUTH_ARGS=()
EXPLOIT_AUTH_ARGS=()
[[ -n "$COOKIE_VALUE" ]] && VERIFY_AUTH_ARGS+=(--cookie "$COOKIE_VALUE") && EXPLOIT_AUTH_ARGS+=(--cookie "$COOKIE_VALUE")
[[ -n "$COOKIE_FILE_PATH" ]] && VERIFY_AUTH_ARGS+=(--cookie-file "$COOKIE_FILE_PATH") && EXPLOIT_AUTH_ARGS+=(--cookie-file "$COOKIE_FILE_PATH")
[[ -n "$AUTH_STATE_FILE" ]] && VERIFY_AUTH_ARGS+=(--auth-state "$AUTH_STATE_FILE") && EXPLOIT_AUTH_ARGS+=(--auth-state "$AUTH_STATE_FILE")
LOGFILE="$OUTDIR/pipeline.log"

log(){ echo "[$(date '+%H:%M:%S')] $1" | tee -a "$LOGFILE"; }
run_stage(){
  local stage_num="$1" stage_key="$2" desc="$3"; shift 3
  TOTAL=$((TOTAL+1))
  local action="run"
  action=$(bash "$SCRIPTS/workspace-state.sh" should-run --workspace-id "$WORKSPACE_ID" --stage "$stage_key" 2>/dev/null || echo run)
  if [[ "$action" == "skip" ]]; then
    PASS=$((PASS+1))
    log "=== 阶段${stage_num}: ${desc} ==="
    log "  ⏭️ 已完成，按 workspace resume 跳过 (${WORKSPACE_ID})"
    return 0
  fi
  bash "$SCRIPTS/workspace-state.sh" stage-start --workspace-id "$WORKSPACE_ID" --stage "$stage_key" --label "$desc" >/dev/null 2>&1 || true
  log "=== 阶段${stage_num}: ${desc} ==="
  "$@" >> "$LOGFILE" 2>&1
  local rc=$?
  if [ $rc -eq 0 ]; then
    PASS=$((PASS+1)); log "  ✅ 完成"
    bash "$SCRIPTS/workspace-state.sh" stage-finish --workspace-id "$WORKSPACE_ID" --stage "$stage_key" --status success --outputs "$OUTDIR" >/dev/null 2>&1 || true
  else
    log "  ⚠️ 返回码 $rc"
    bash "$SCRIPTS/workspace-state.sh" stage-finish --workspace-id "$WORKSPACE_ID" --stage "$stage_key" --status failed --outputs "$OUTDIR" >/dev/null 2>&1 || true
  fi
}

log "=========================================="
log "recon-pipeline v${VERSION}"
log "模式: ${MODE} | 目标: ${NAME}"
log "workspace: ${WORKSPACE_ID}"
log "输出: ${OUTDIR}"
[[ -n "$AUTH_STATE_FILE" ]] && log "认证态模板: ${AUTH_STATE_FILE}"
[[ -n "$COOKIE_FILE_PATH" ]] && log "cookie-file: ${COOKIE_FILE_PATH}"
log "=========================================="

audit_summary=""
scan_report=""
asset_report=""
knowledge_file=""
consistency_file=""
scan_input=""
interface_report=""
interface_interesting_file=""
web_scrape_report=""
interesting_endpoints_file=""
exploit_followups_file=""
auth_candidates_file=""
triage_report_file=""
policy_report_file=""
verified_report=""
candidate_queue_file=""
reportable_file=""
finish_stage=6

if [ "$MODE" = "domain" ]; then
  run_stage 1 "asset-snapshot" "资产快照 (asset-stack)" bash "$SCRIPTS/asset-stack.sh" -m snapshot -d "$DOMAIN" -o "$OUTDIR"
  asset_report="$OUTDIR/asset-snapshot-${DOMAIN}-${DATE_FMT}.md"
  latest_httpx=$(ls -1t "$OUTDIR"/httpx_${DOMAIN}_*.txt 2>/dev/null | head -1 || true)
  scan_input="$OUTDIR/alive-targets-${DOMAIN}.txt"
  if [ -n "$latest_httpx" ] && [ -f "$latest_httpx" ]; then
    awk '{print $1}' "$latest_httpx" | awk 'NF && !seen[$0]++' > "$scan_input"
  fi
  if [ ! -s "$scan_input" ]; then
    if echo "$DOMAIN" | grep -q '^www\.'; then
      printf 'https://%s\n' "$DOMAIN" > "$scan_input"
    else
      printf 'https://www.%s\n' "$DOMAIN" > "$scan_input"
    fi
  fi
  run_stage 2 "interface-inventory" "接口资产清单 (interface-inventory)" bash "$SCRIPTS/asset-interface-inventory.sh" -i "$scan_input" -o "$OUTDIR"
  interface_report=$(ls -1t "$OUTDIR"/interface-inventory-*.md 2>/dev/null | head -1 || true)
  interface_interesting_file=$(ls -1t "$OUTDIR"/interface-interesting-*.txt 2>/dev/null | head -1 || true)
  # 若接口清单产出了高价值路径，把它合并进 scan_input 供后续扫描使用
  if [ -n "$interface_interesting_file" ] && [ -s "$interface_interesting_file" ]; then
    cat "$interface_interesting_file" >> "$scan_input"
    sort -u "$scan_input" -o "$scan_input"
  fi
  run_stage 3 "full-scan" "统一扫描 (scan-stack full on alive assets)" bash "$SCRIPTS/scan-stack.sh" -m full -t "$scan_input" -o "$OUTDIR"
  run_stage 4 "web-scrape" "网页深挖 (Scrapling)" bash "$SCRIPTS/asset-web-scrape.sh" -i "$scan_input" -o "$OUTDIR" --max 5
  web_scrape_report="$OUTDIR/web-scrape-report.md"
  interesting_endpoints_file="$OUTDIR/interesting-endpoints.txt"
  run_stage 5 "knowledge-apply" "知识反哺 (promoted skills)" bash "$SCRIPTS/apply-recon-knowledge.sh" -o "$OUTDIR" -t "$DOMAIN" -m web --probe-file "$latest_httpx"
  knowledge_file="$OUTDIR/recon-knowledge-brief.md"
  run_stage 6 "queue-exploit-followups" "派生 exploit 跟进任务" bash "$SCRIPTS/queue-exploit-followups.sh" -o "$OUTDIR" -t "$DOMAIN" --source-id "recon-pipeline:${DOMAIN}:${DATE_FMT}" --max 3 --dispatch-now
  exploit_followups_file="$OUTDIR/exploit-followups.md"
  run_stage 7 "report-stack" "自动报告 (report-stack)" bash "$SCRIPTS/report-stack.sh" -n "$DOMAIN" -i "$OUTDIR" -o "$OUTDIR" -d "$DATE_RAW" --workspace-id "$WORKSPACE_ID"
  scan_report="$OUTDIR/report-${DOMAIN}-${DATE_FMT}.md"
  [ -f "$scan_report" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key final_report_path --value "$scan_report" >/dev/null 2>&1 || true
  # 浏览器二次验证：对扫描发现做渲染验证过滤假阳性
  latest_nuclei=$(ls -1t "$OUTDIR"/nuclei_*.txt 2>/dev/null | head -1 || true)
  if [ -n "$latest_nuclei" ] && [ -s "$latest_nuclei" ] && [ -f "$SCRIPTS/finding-verifier.sh" ]; then
    run_stage 8 "visual-verify" "浏览器二次验证 (visual-verify)" bash "$SCRIPTS/finding-verifier.sh" --input "$latest_nuclei" --output "$OUTDIR" "${VERIFY_AUTH_ARGS[@]}"
    verified_report=$(ls -1t "$OUTDIR"/verified-findings-*.md 2>/dev/null | head -1 || true)
    latest_verify_json=$(ls -1t "$OUTDIR"/verified-findings-*.json 2>/dev/null | head -1 || true)
    [ -n "$latest_verify_json" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key exploit_results_snapshot --value "$latest_verify_json" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段8: 浏览器二次验证 ==="; log "  ⚠️ 跳过：无扫描结果或 finding-verifier.sh 不存在"
  fi
  run_stage 9 "exploit-results-merge" "Exploit 结果回写" bash "$SCRIPTS/exploit-results-merge.sh" -o "$OUTDIR" -t "$DOMAIN" -d "$DATE_FMT"
  finish_stage=10
elif [ "$MODE" = "self" ]; then
  self_targets="$OUTDIR/self-targets.txt"
  printf '%s\n' \
    'http://127.0.0.1' \
    'https://127.0.0.1' \
    'http://127.0.0.1:18789' \
    'http://127.0.0.1:3000' \
    'http://127.0.0.1:8080' \
    'https://127.0.0.1:8443' \
    'http://localhost' \
    'http://localhost:18789' \
    'http://localhost:3000' \
    'http://localhost:8080' > "$self_targets"
  run_stage 1 "self-probe" "本机探测 (scan-stack probe)" bash "$SCRIPTS/scan-stack.sh" -m probe -t "$self_targets" -o "$OUTDIR"
  latest_probe=$(ls -1t "$OUTDIR"/probe_*.txt 2>/dev/null | head -1 || true)
  if [ -n "$latest_probe" ] && [ -f "$latest_probe" ]; then
    run_stage 2 "self-nuclei" "本机漏洞扫描 (scan-stack nuclei)" bash "$SCRIPTS/scan-stack.sh" -m nuclei -t "$latest_probe" -o "$OUTDIR"
    run_stage 3 "self-web-scrape" "网页深挖 (Scrapling)" bash "$SCRIPTS/asset-web-scrape.sh" -i "$latest_probe" -o "$OUTDIR" --max 5
    web_scrape_report="$OUTDIR/web-scrape-report.md"
    interesting_endpoints_file="$OUTDIR/interesting-endpoints.txt"
    run_stage 4 "self-knowledge-apply" "知识反哺 (promoted skills)" bash "$SCRIPTS/apply-recon-knowledge.sh" -o "$OUTDIR" -t "self" -m web --probe-file "$latest_probe"
    knowledge_file="$OUTDIR/recon-knowledge-brief.md"
    run_stage 5 "self-queue-exploit-followups" "派生 exploit 跟进任务" bash "$SCRIPTS/queue-exploit-followups.sh" -o "$OUTDIR" -t "self" --source-id "recon-pipeline:self:${DATE_FMT}" --max 3 --dispatch-now
    exploit_followups_file="$OUTDIR/exploit-followups.md"
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段2: 本机漏洞扫描 (scan-stack nuclei) ==="; log "  ⚠️ 跳过：未发现 probe 输出"
    TOTAL=$((TOTAL+1)); log "=== 阶段3: 网页深挖 (Scrapling) ==="; log "  ⚠️ 跳过：未发现 probe 输出"
    TOTAL=$((TOTAL+1)); log "=== 阶段4: 知识反哺 (promoted skills) ==="; log "  ⚠️ 跳过：未发现 probe 输出"
    TOTAL=$((TOTAL+1)); log "=== 阶段5: 派生 exploit 跟进任务 ==="; log "  ⚠️ 跳过：未发现 probe 输出"
  fi
  run_stage 6 "gateway-status" "OpenClaw 网关状态" bash -lc 'openclaw gateway status'
  run_stage 7 "report-stack" "自动报告 (report-stack)" bash "$SCRIPTS/report-stack.sh" -n "self" -i "$OUTDIR" -o "$OUTDIR" -d "$DATE_RAW" --workspace-id "$WORKSPACE_ID"
  scan_report="$OUTDIR/report-self-${DATE_FMT}.md"
  [ -f "$scan_report" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key final_report_path --value "$scan_report" >/dev/null 2>&1 || true
  audit_summary="本机自扫"
  run_stage 8 "self-exploit-results-merge" "Exploit 结果回写" bash "$SCRIPTS/exploit-results-merge.sh" -o "$OUTDIR" -t "self" -d "$DATE_FMT"
  finish_stage=9
else
  run_stage 1 "quick-interface-inventory" "接口资产清单 (interface-inventory)" bash "$SCRIPTS/asset-interface-inventory.sh" -t "$TARGET" -o "$OUTDIR" --quick
  interface_report=$(ls -1t "$OUTDIR"/interface-inventory-*.md 2>/dev/null | head -1 || true)
  interface_interesting_file=$(ls -1t "$OUTDIR"/interface-interesting-*.txt 2>/dev/null | head -1 || true)
  run_stage 2 "quick-full-scan" "统一扫描 (scan-stack full)" bash "$SCRIPTS/scan-stack.sh" -m full -t "$TARGET" -o "$OUTDIR"
  run_stage 3 "auth-regression" "认证回归候选生成 (auth-regression)" bash "$SCRIPTS/auth-regression.sh" -t "$TARGET" -o "$OUTDIR"
  auth_candidates_file=$(ls -1t "$OUTDIR"/auth_candidates_*.json 2>/dev/null | head -1 || true)
  candidate_queue_file="$auth_candidates_file"
  [ -n "$auth_candidates_file" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key candidate_queue_snapshot --value "$auth_candidates_file" >/dev/null 2>&1 || true
  if [ -n "$SOURCE_REPO" ] && [ -d "$SOURCE_REPO" ] && [ -n "$auth_candidates_file" ] && [ -f "$SCRIPTS/static-correlation.sh" ]; then
    run_stage 4 "static-correlation" "白盒静动态关联 (code-index -> attack-path-planner -> candidate-correlator)" bash "$SCRIPTS/static-correlation.sh" --repo "$SOURCE_REPO" --auth-candidates "$auth_candidates_file" --runtime-target "$TARGET" --outdir "$OUTDIR"
    candidate_queue_file="$OUTDIR/candidate-queue.json"
    [ -f "$candidate_queue_file" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key candidate_queue_snapshot --value "$candidate_queue_file" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段4: 白盒静动态关联 ==="; log "  ⚠️ 跳过：未提供 source_repo 或 static-correlation.sh 不存在"
  fi
  if [ -n "$candidate_queue_file" ] && [ -f "$candidate_queue_file" ] && [ -f "$SCRIPTS/triage-gate.sh" ]; then
    run_stage 5 "triage-gate" "Triage Gate 三元组分析" bash "$SCRIPTS/triage-gate.sh" --input "$candidate_queue_file" --outdir "$OUTDIR"
    triage_report_file=$(ls -1t "$OUTDIR"/triage-gate-*.md 2>/dev/null | head -1 || true)
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段5: Triage Gate 三元组分析 ==="; log "  ⚠️ 跳过：缺少 candidate queue 或 triage-gate.sh"
  fi
  latest_triage_json=$(ls -1t "$OUTDIR"/triage-gate-*.json 2>/dev/null | head -1 || true)
  if [ -n "$latest_triage_json" ] && [ -f "$latest_triage_json" ] && [ -f "$SCRIPTS/policy-checker.sh" ]; then
    run_stage 6 "policy-checker" "Policy Check 区分 bug/vulnerability" bash "$SCRIPTS/policy-checker.sh" --input "$latest_triage_json" --outdir "$OUTDIR"
    policy_report_file=$(ls -1t "$OUTDIR"/policy-check-*.md 2>/dev/null | head -1 || true)
    latest_policy_json=$(ls -1t "$OUTDIR"/policy-check-*.json 2>/dev/null | head -1 || true)
    [ -n "$latest_policy_json" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key reportable_findings_snapshot --value "$latest_policy_json" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段6: Policy Check ==="; log "  ⚠️ 跳过：缺少 triage-gate json 或 policy-checker.sh"
  fi
  latest_policy_json=$(ls -1t "$OUTDIR"/policy-check-*.json 2>/dev/null | head -1 || true)
  latest_exploit_json=""
  if [ -n "$latest_policy_json" ] && [ -f "$latest_policy_json" ] && [ -f "$SCRIPTS/exploit-runner.sh" ]; then
    run_stage 7 "exploit-runner" "动态利用验证 (exploit-runner)" bash "$SCRIPTS/exploit-runner.sh" --policy "$latest_policy_json" --outdir "$OUTDIR" --workspace-id "$WORKSPACE_ID" "${EXPLOIT_AUTH_ARGS[@]}"
    latest_exploit_json=$(ls -1t "$OUTDIR"/exploit-results-*.json 2>/dev/null | head -1 || true)
    [ -n "$latest_exploit_json" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key exploit_results_snapshot --value "$latest_exploit_json" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段7: 动态利用验证 ==="; log "  ⚠️ 跳过：缺少 policy json 或 exploit-runner.sh"
  fi
  if [ -n "$latest_policy_json" ] && [ -n "$latest_exploit_json" ] && [ -f "$SCRIPTS/report-gate.sh" ]; then
    run_stage 8 "report-gate" "最终报告门禁 (report-gate)" bash "$SCRIPTS/report-gate.sh" --policy "$latest_policy_json" --exploit "$latest_exploit_json" --out-json "$OUTDIR/reportable-findings.json" --out-md "$OUTDIR/reportable-findings.md" --workspace-id "$WORKSPACE_ID"
    reportable_file="$OUTDIR/reportable-findings.json"
    [ -f "$reportable_file" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key reportable_findings_snapshot --value "$reportable_file" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段8: 最终报告门禁 ==="; log "  ⚠️ 跳过：缺少 exploit 结果或 report-gate.sh"
  fi
  run_stage 9 "target-web-scrape" "网页深挖 (Scrapling)" bash "$SCRIPTS/asset-web-scrape.sh" -t "$TARGET" -o "$OUTDIR" --max 1
  web_scrape_report="$OUTDIR/web-scrape-report.md"
  interesting_endpoints_file="$OUTDIR/interesting-endpoints.txt"
  latest_probe=$(ls -1t "$OUTDIR"/probe_*.txt 2>/dev/null | head -1 || true)
  # 阶段 9.5: 逻辑漏洞推理引擎（仅在发现表单或认证面时触发）
  if [[ -f "$SCRIPTS/logic-vuln-reasoning.py" && -f "$OUTDIR/web-scrape-summary.json" ]]; then
    has_forms=$(python3 -c "import json; d=json.load(open('$OUTDIR/web-scrape-summary.json')); print(sum(t.get('forms_count',0) for t in d.get('targets',[])))" 2>/dev/null || echo 0)
    has_auth=$(ls "$OUTDIR"/verify-*/auth.json 2>/dev/null | head -1 || true)
    if [[ "$has_forms" -gt 0 ]] || [[ -n "$has_auth" ]]; then
      run_stage 9.5 "logic-reasoning" "逻辑漏洞推理引擎" python3 "$SCRIPTS/logic-vuln-reasoning.py" --recon-dir "$OUTDIR" --target "$TARGET" --max-rounds 5 --timeout 900
    else
      log "=== 阶段9.5: 逻辑漏洞推理引擎 ==="; log "  ⏭️ 跳过：无表单或认证面"
    fi
  fi
  run_stage 10 "target-knowledge-apply" "知识反哺 (promoted skills)" bash "$SCRIPTS/apply-recon-knowledge.sh" -o "$OUTDIR" -t "$TARGET" -m web --probe-file "$latest_probe"
  knowledge_file="$OUTDIR/recon-knowledge-brief.md"
  run_stage 11 "target-queue-exploit-followups" "派生 exploit 跟进任务" bash "$SCRIPTS/queue-exploit-followups.sh" -o "$OUTDIR" -t "$TARGET" --source-id "recon-pipeline:${NAME}:${DATE_FMT}" --max 3 --dispatch-now
  exploit_followups_file="$OUTDIR/exploit-followups.md"
  run_stage 12 "target-report-stack" "自动报告 (report-stack)" bash "$SCRIPTS/report-stack.sh" -n "$NAME" -i "$OUTDIR" -o "$OUTDIR" -d "$DATE_RAW" --workspace-id "$WORKSPACE_ID"
  scan_report="$OUTDIR/report-${NAME}-${DATE_FMT}.md"
  [ -f "$scan_report" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key final_report_path --value "$scan_report" >/dev/null 2>&1 || true
  latest_nuclei=$(ls -1t "$OUTDIR"/nuclei_*.txt 2>/dev/null | head -1 || true)
  if [ -n "$latest_nuclei" ] && [ -s "$latest_nuclei" ] && [ -f "$SCRIPTS/finding-verifier.sh" ]; then
    run_stage 13 "target-visual-verify" "浏览器二次验证 (visual-verify)" bash "$SCRIPTS/finding-verifier.sh" --input "$latest_nuclei" --output "$OUTDIR"
    verified_report=$(ls -1t "$OUTDIR"/verified-findings-*.md 2>/dev/null | head -1 || true)
    latest_verify_json=$(ls -1t "$OUTDIR"/verified-findings-*.json 2>/dev/null | head -1 || true)
    [ -n "$latest_verify_json" ] && bash "$SCRIPTS/workspace-state.sh" attach --workspace-id "$WORKSPACE_ID" --key exploit_results_snapshot --value "$latest_verify_json" >/dev/null 2>&1 || true
  else
    TOTAL=$((TOTAL+1)); log "=== 阶段13: 浏览器二次验证 ==="; log "  ⚠️ 跳过"
  fi
  run_stage 14 "target-exploit-results-merge" "Exploit 结果回写" bash "$SCRIPTS/exploit-results-merge.sh" -o "$OUTDIR" -t "$TARGET" -d "$DATE_FMT"
  finish_stage=15
  latest_auth=$(ls -1t "$OUTDIR"/auth_result_*.txt 2>/dev/null | head -1 || true)
  latest_policy_json=$(ls -1t "$OUTDIR"/policy-check-*.json 2>/dev/null | head -1 || true)
  if [ -n "$latest_auth" ] && [ -f "$latest_auth" ]; then
    auth_pass=$(grep -c '✅ PASS' "$latest_auth" 2>/dev/null || true)
    auth_candidates=$(grep -c 'CANDIDATE' "$latest_auth" 2>/dev/null || true)
    auth_pass=${auth_pass:-0}
    auth_candidates=${auth_candidates:-0}
    audit_summary="认证回归: PASS=${auth_pass} CANDIDATE=${auth_candidates}"
  fi
  if [ -n "$candidate_queue_file" ] && [ -f "$candidate_queue_file" ]; then
    matched_static=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("matched_count", 0))' "$candidate_queue_file" 2>/dev/null || echo 0)
    audit_summary="${audit_summary} STATIC_MATCH=${matched_static}"
  fi
  if [ -n "$latest_policy_json" ] && [ -f "$latest_policy_json" ]; then
    reportable_count=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("reportable_count", 0))' "$latest_policy_json" 2>/dev/null || echo 0)
    audit_summary="${audit_summary} REPORTABLE=${reportable_count}"
  fi
fi

run_stage "$finish_stage" "finish-consistency-check" "收尾一致性检查" bash "$SCRIPTS/task-finish-check.sh"
consistency_file="/root/.openclaw/workspace/memory/consistency/${DATE_FMT}.txt"

PIPE_REPORT="$OUTDIR/pipeline-report.md"
probe_file=$(ls -1t "$OUTDIR"/probe_*.txt 2>/dev/null | head -1 || true)
nuclei_file=$(ls -1t "$OUTDIR"/nuclei_*.txt 2>/dev/null | head -1 || true)
afrog_file=$(ls -1t "$OUTDIR"/afrog_*.txt 2>/dev/null | head -1 || true)
sub_count=0
[ -f "$OUTDIR/subdomains.txt" ] && sub_count=$(wc -l < "$OUTDIR/subdomains.txt" 2>/dev/null || echo 0)
probe_count=0
[ -n "$probe_file" ] && [ -f "$probe_file" ] && probe_count=$(wc -l < "$probe_file" 2>/dev/null || echo 0)
nuclei_count=0
[ -n "$nuclei_file" ] && [ -f "$nuclei_file" ] && nuclei_count=$(wc -l < "$nuclei_file" 2>/dev/null || echo 0)
afrog_count=0
[ -n "$afrog_file" ] && [ -s "$afrog_file" ] && afrog_count=$(wc -l < "$afrog_file" 2>/dev/null || echo 0)
web_paths_count=0
[ -n "$interesting_endpoints_file" ] && [ -f "$interesting_endpoints_file" ] && web_paths_count=$(wc -l < "$interesting_endpoints_file" 2>/dev/null || echo 0)

{
  echo "# 侦察流水线综合报告 — ${NAME}"
  echo ""
  echo "> 日期: ${DATE_FMT}"
  echo "> 模式: ${MODE}"
  echo "> 版本: recon-pipeline v${VERSION}"
  echo ""
  echo "## 1. 流水线阶段"
  echo ""
  if [ "$MODE" = "domain" ]; then
    echo "1. 资产快照 (asset-stack)"
    echo "2. 接口资产清单 (interface-inventory) ← 先盘入口"
    echo "3. 统一扫描 (scan-stack full on alive assets)"
    echo "4. 网页深挖 (Scrapling)"
    echo "5. 知识反哺 (promoted skills)"
    echo "6. 派生 exploit 跟进任务"
    echo "7. 自动报告 (report-stack)"
    echo "8. Exploit 结果回写"
    echo "9. 收尾一致性检查"
  elif [ "$MODE" = "self" ]; then
    echo "1. 本机探测 (scan-stack probe)"
    echo "2. 本机漏洞扫描 (scan-stack nuclei)"
    echo "3. 网页深挖 (Scrapling)"
    echo "4. 知识反哺 (promoted skills)"
    echo "5. 派生 exploit 跟进任务"
    echo "6. OpenClaw 网关状态"
    echo "7. 自动报告 (report-stack)"
    echo "8. Exploit 结果回写"
    echo "9. 收尾一致性检查"
  else
    echo "1. 接口资产清单 (interface-inventory --quick) ← 先盘入口"
    echo "2. 统一扫描 (scan-stack full)"
    echo "3. 认证回归候选生成 (auth-regression)"
    echo "4. 白盒静动态关联 (code-index -> attack-path-planner -> candidate-correlator)"
    echo "5. Triage Gate 三元组分析"
    echo "6. Policy Check 区分 bug/vulnerability"
    echo "7. 动态利用验证 (exploit-runner)"
    echo "8. 最终报告门禁 (report-gate)"
    echo "9. 网页深挖 (Scrapling)"
    echo "9.5 逻辑漏洞推理引擎 (LLM 多轮推理) ← 发现表单时自动触发"
    echo "10. 知识反哺 (promoted skills)"
    echo "11. 派生 exploit 跟进任务"
    echo "12. 自动报告 (report-stack)"
    echo "13. 浏览器二次验证 (visual-verify)"
    echo "14. Exploit 结果回写"
    echo "15. 收尾一致性检查"
  fi
  echo ""
  echo "## 2. 产物"
  echo ""
  [ -n "$interface_report" ] && [ -f "$interface_report" ] && echo "- 接口资产清单: \`$interface_report\`"
  [ -f "$asset_report" ] && echo "- 资产快照: \`$asset_report\`"
  [ -f "$scan_report" ] && echo "- 扫描报告: \`$scan_report\`"
  [ -f "$knowledge_file" ] && echo "- 知识反哺: \`$knowledge_file\`"
  [ -f "$web_scrape_report" ] && echo "- 网页深挖: \`$web_scrape_report\`"
  [ -f "$interesting_endpoints_file" ] && echo "- 关键路径: \`$interesting_endpoints_file\`"
  [ -f "$auth_candidates_file" ] && echo "- 认证回归候选: \`$auth_candidates_file\`"
  [ -f "$candidate_queue_file" ] && echo "- 静动态关联候选队列: \`$candidate_queue_file\`"
  [ -f "$triage_report_file" ] && echo "- Triage Gate: \`$triage_report_file\`"
  [ -f "$policy_report_file" ] && echo "- Policy Check: \`$policy_report_file\`"
  [ -f "$reportable_file" ] && echo "- Report Gate 结果: \`$reportable_file\`"
  [ -f "$exploit_followups_file" ] && echo "- Exploit 跟进任务: \`$exploit_followups_file\`"
  [ -f "$verified_report" ] && echo "- 浏览器二次验证: \`$verified_report\`"
  [ -f "$consistency_file" ] && echo "- 一致性检查: \`$consistency_file\`"
  echo "- 原始目录: \`$OUTDIR\`"
  echo ""
  echo "## 3. 摘要"
  echo ""
  echo "| 项目 | 结果 |"
  echo "|------|------|"
  [ -n "$interface_report" ] && [ -f "$interface_report" ] && echo "| 接口清单(HIGH+CRITICAL) | 已生成 |"
  [ "$MODE" = "domain" ] && echo "| 子域名 | ${sub_count} |"
  echo "| probe 存活服务 | ${probe_count} |"
  echo "| nuclei 发现 | ${nuclei_count} |"
  echo "| afrog 发现 | ${afrog_count} |"
  echo "| 网页关键路径 | ${web_paths_count} |"
  [ -f "$exploit_followups_file" ] && echo "| exploit 跟进 | 已派单 |"
  [ -n "$audit_summary" ] && echo "| 认证回归 | ${audit_summary#认证回归: } |"
  [ -f "$knowledge_file" ] && echo "| 知识反哺 | 已生成 |"
  echo "| 流水线阶段 | ${PASS}/${TOTAL} 完成 |"
  echo ""
  echo "## 4. 下一步"
  echo ""
  echo "- 若为公网目标，优先处理 low/high 风险项"
  echo "- 若为 API 网关，优先处理认证回归中的 FAIL/WARN"
  echo "- 复核网页深挖阶段产出的登录/管理/API/上传等高价值入口"
  echo "- 若为自有域名，复用 asset-stack 做周期性快照对比"
  echo "- 若为本机自扫，优先查看 probe / nuclei / gateway 状态输出"
  echo ""
  echo "---"
  echo "*由 recon-pipeline v${VERSION} 自动生成*"
} > "$PIPE_REPORT"

log "综合报告: $PIPE_REPORT"
log "=========================================="
log "流水线完成: ${PASS}/${TOTAL} 阶段"
log "=========================================="