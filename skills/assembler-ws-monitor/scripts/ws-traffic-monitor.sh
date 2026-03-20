#!/usr/bin/env bash
# ws-traffic-monitor.sh — WebSocket 流量安全监控
# 灵感来源: Caido × Mastermind AI WebSocket Traffic Monitoring
#
# 功能:
#   1. 抓取目标的 WebSocket 流量（通过 Chromium）
#   2. 扫描消息中的安全相关模式（JWT/API Key/SQL/RCE 等）
#   3. HIGH+ 告警写入 findings vault
#   4. 支持持续监控和单次扫描模式
#
# 用法:
#   ws-traffic-monitor.sh --url wss://example.com/ws
#   ws-traffic-monitor.sh --url https://example.com --discover
#   ws-traffic-monitor.sh --target example.com --duration 60

set -euo pipefail

WS="${OPENCLAW_WORKSPACE:-/root/.openclaw/workspace}"
OUTDIR="$WS/memory/runtime/ws-monitor"
VAULT_DIR="$WS/memory/findings"
URL=""
TARGET=""
DURATION=30
DISCOVER=false

log() { echo "[ws-monitor] $(date -u '+%H:%M:%S') $*"; }

usage() {
  cat <<'USAGE'
ws-traffic-monitor.sh — WebSocket 流量安全监控

用法:
  ws-traffic-monitor.sh --url wss://example.com/ws [--duration 60]
  ws-traffic-monitor.sh --target example.com --discover
  ws-traffic-monitor.sh --url https://example.com --discover --duration 120

选项:
  --url URL        WebSocket 或 HTTP URL
  --target DOMAIN  目标域名（自动寻找 WS 端点）
  --discover       先发现 WS 端点再监控
  --duration N     监控秒数（默认 30）
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) URL="$2"; shift 2 ;;
    --target) TARGET="$2"; shift 2 ;;
    --discover) DISCOVER=true; shift ;;
    --duration) DURATION="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1" >&2; exit 1 ;;
  esac
done

mkdir -p "$OUTDIR" "$VAULT_DIR"
TS=$(date '+%Y%m%d_%H%M%S')

if [[ -n "$TARGET" && -z "$URL" ]]; then
  URL="https://$TARGET"
  DISCOVER=true
fi

[[ -n "$URL" ]] || { echo "[ERROR] 需要 --url 或 --target" >&2; exit 1; }

RESULT_FILE="$OUTDIR/ws-scan-${TS}.json"

node - "$URL" "$DISCOVER" "$DURATION" "$RESULT_FILE" "$VAULT_DIR" <<'NODEJS'
const url = process.argv[2];
const discover = process.argv[3] === 'true';
const duration = parseInt(process.argv[4]) * 1000;
const resultFile = process.argv[5];
const vaultDir = process.argv[6];
const fs = require('fs');
const path = require('path');

const WS_ALERT_PATTERNS = [
  { name: "JWT in WS",     pattern: /eyJ[A-Za-z0-9_-]{20,}\.eyJ[A-Za-z0-9_-]+/,                  severity: "high" },
  { name: "Bearer token",  pattern: /"(?:token|access_token)":\s*"[^"]{20,}"/,                     severity: "high" },
  { name: "API key",       pattern: /"(?:api_?key|apikey)":\s*"[^"]{16,}"/,                        severity: "medium" },
  { name: "Admin action",  pattern: /"(?:action|type)":\s*"(?:admin|delete|promote|ban)"/,          severity: "medium" },
  { name: "Role change",   pattern: /"(?:role|permission|privilege)":\s*"[^"]*"/,                   severity: "medium" },
  { name: "Payment data",  pattern: /"(?:amount|price|payment|balance)":\s*[\d"]/,                  severity: "medium" },
  { name: "SQL in WS",     pattern: /(?:SELECT|INSERT|UPDATE|DELETE)\s+(?:FROM|INTO)/i,             severity: "high" },
  { name: "Command exec",  pattern: /(?:exec|eval|system|popen|subprocess|child_process)/,          severity: "high" },
  { name: "Internal URL",  pattern: /(?:localhost|127\.0\.0\.1|10\.\d+\.\d+\.\d+|192\.168\.)/,     severity: "medium" },
  { name: "Debug mode",    pattern: /"(?:debug|verbose)":\s*true/,                                   severity: "low" },
  { name: "Path traversal",pattern: /\.\.[\/\\]/,                                                    severity: "high" },
  { name: "HTML injection",pattern: /<(?:script|img|iframe|svg|on\w+)/i,                             severity: "medium" },
  { name: "Private key",   pattern: /-----BEGIN (?:RSA |EC )?PRIVATE KEY-----/,                      severity: "critical" },
];

async function run() {
  let puppeteer;
  try {
    puppeteer = require('puppeteer');
  } catch {
    console.log('[ws-monitor] puppeteer not available, using basic mode');
    const result = {
      timestamp: new Date().toISOString(),
      url,
      status: 'no-puppeteer',
      note: 'Install puppeteer for full WS monitoring: npm install puppeteer'
    };
    fs.writeFileSync(resultFile, JSON.stringify(result, null, 2));
    return;
  }

  const browser = await puppeteer.launch({
    headless: 'new',
    args: ['--no-sandbox', '--disable-setuid-sandbox', '--disable-dev-shm-usage'],
    executablePath: '/usr/bin/chromium-browser'
  });

  const page = await browser.newPage();
  const wsMessages = [];
  const alerts = [];
  const wsEndpoints = [];

  const cdp = await page.createCDPSession();
  await cdp.send('Network.enable');

  cdp.on('Network.webSocketCreated', (params) => {
    wsEndpoints.push({ url: params.url, id: params.requestId });
    console.log(`[ws-monitor] WS found: ${params.url}`);
  });

  cdp.on('Network.webSocketFrameReceived', (params) => {
    const data = params.response?.payloadData || '';
    const msg = { direction: 'received', data: data.substring(0, 2000), timestamp: new Date().toISOString() };
    wsMessages.push(msg);

    for (const rule of WS_ALERT_PATTERNS) {
      if (rule.pattern.test(data)) {
        const alert = {
          rule: rule.name,
          severity: rule.severity,
          timestamp: msg.timestamp,
          snippet: data.substring(0, 300),
          ws_url: wsEndpoints.length > 0 ? wsEndpoints[wsEndpoints.length - 1].url : url
        };
        alerts.push(alert);
        console.log(`[ALERT] ${rule.severity.toUpperCase()} - ${rule.name}: ${data.substring(0, 100)}`);
      }
    }
  });

  cdp.on('Network.webSocketFrameSent', (params) => {
    const data = params.response?.payloadData || '';
    wsMessages.push({ direction: 'sent', data: data.substring(0, 2000), timestamp: new Date().toISOString() });
  });

  try {
    console.log(`[ws-monitor] Loading: ${url}`);
    await page.goto(url, { waitUntil: 'networkidle2', timeout: 15000 }).catch(() => {});
    console.log(`[ws-monitor] Monitoring for ${duration/1000}s...`);
    await new Promise(r => setTimeout(r, duration));
  } catch (e) {
    console.log(`[ws-monitor] Page error: ${e.message}`);
  }

  await browser.close();

  const today = new Date().toISOString().split('T')[0];
  if (alerts.length > 0) {
    const vaultFile = path.join(vaultDir, `${today}.md`);
    let content = '';
    for (const a of alerts) {
      content += `\n### [WS] ${a.rule} (${a.severity})\n`;
      content += `- **WS URL**: ${a.ws_url}\n`;
      content += `- **Time**: ${a.timestamp}\n`;
      content += `- **Snippet**: \`${a.snippet.replace(/`/g, "'")}\`\n`;
    }
    fs.appendFileSync(vaultFile, content);
  }

  const result = {
    timestamp: new Date().toISOString(),
    target_url: url,
    duration_s: duration / 1000,
    ws_endpoints_found: wsEndpoints.length,
    ws_endpoints: wsEndpoints.map(e => e.url),
    messages_captured: wsMessages.length,
    alerts: alerts,
    alert_summary: {
      critical: alerts.filter(a => a.severity === 'critical').length,
      high: alerts.filter(a => a.severity === 'high').length,
      medium: alerts.filter(a => a.severity === 'medium').length,
      low: alerts.filter(a => a.severity === 'low').length,
    }
  };

  fs.writeFileSync(resultFile, JSON.stringify(result, null, 2));
  console.log(`\n[ws-monitor] 完成: ${wsEndpoints.length} WS端点, ${wsMessages.length} 消息, ${alerts.length} 告警`);
  console.log(`[ws-monitor] 结果: ${resultFile}`);
}

run().catch(e => {
  console.error(`[ws-monitor] Fatal: ${e.message}`);
  process.exit(1);
});
NODEJS

log "WS 监控结果: $RESULT_FILE"
if [[ -f "$RESULT_FILE" ]]; then
  ALERTS=$(python3 -c "import json; d=json.load(open('$RESULT_FILE')); print(len(d.get('alerts',[])))" 2>/dev/null || echo 0)
  log "检测到 $ALERTS 条安全告警"
fi
