#!/bin/bash
# prioritize-findings.sh — 发现项优先级引擎
# 输入: Markdown 报告或 nuclei/auth 文本输出
# 输出: 按优先级排序的 Markdown 修复清单

set +e
VERSION="1.0.0"
INPUT=""
OUTDIR="/root/.openclaw/workspace/memory/priorities"
NAME=""

usage() {
  cat <<USAGE
prioritize-findings v${VERSION} — 发现项优先级排序

用法:
  prioritize-findings.sh -i <输入文件> -n <目标名> [-o 输出目录]

选项:
  -i, --input    输入文件 (Markdown 报告或扫描结果)
  -n, --name     目标名称
  -o, --outdir   输出目录 (默认: ${OUTDIR})
  -h, --help     显示帮助

示例:
  prioritize-findings.sh -i memory/scans/external-audit-www-camscanner-pro-2026-03-06.md -n www.camscanner.pro
USAGE
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -i|--input) INPUT="$2"; shift 2 ;;
    -n|--name) NAME="$2"; shift 2 ;;
    -o|--outdir) OUTDIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "[ERROR] 未知参数: $1"; usage ;;
  esac
done

[ -n "$INPUT" ] || { echo "[ERROR] 缺少输入文件"; exit 1; }
[ -f "$INPUT" ] || { echo "[ERROR] 输入文件不存在: $INPUT"; exit 1; }
[ -n "$NAME" ] || { echo "[ERROR] 缺少目标名称"; exit 1; }

mkdir -p "$OUTDIR"
DATE_FMT=$(date '+%Y-%m-%d')
OUTFILE="$OUTDIR/priority-${NAME}-${DATE_FMT}.md"

python3 - <<'PY' "$INPUT" "$OUTFILE" "$NAME" "$VERSION"
from pathlib import Path
import re, sys

inp = Path(sys.argv[1]).read_text(encoding='utf-8', errors='ignore')
out = Path(sys.argv[2])
name = sys.argv[3]
ver = sys.argv[4]

# 规则: 识别具体问题 -> 分级 -> 建议
rules = [
    {
        'key': 'TLS 1.0/1.1',
        'patterns': [r'TLS 1\.0', r'TLS 1\.1', r'weak-cipher-suites:tls-1\.0', r'weak-cipher-suites:tls-1\.1'],
        'priority': 'P1',
        'category': '加密配置',
        'why': '已被废弃，存在已知攻击面，且通常可快速修复',
        'fix': '将 Cloudflare 或服务器的最低 TLS 版本提升到 1.2，并禁用旧密码套件'
    },
    {
        'key': '开放注册+无验证',
        'patterns': [r'registration_enabled.*true', r'email_verify_enabled.*false', r'开放注册', r'无邮箱验证'],
        'priority': 'P1',
        'category': '账户安全',
        'why': '容易被批量注册、滥用资源、养号',
        'fix': '至少开启邮箱验证、邀请码或更强的人机校验'
    },
    {
        'key': '公开 settings 暴露版本/文档',
        'patterns': [r'/api/v1/settings/public', r'version', r'doc_url'],
        'priority': 'P2',
        'category': '信息暴露',
        'why': '会帮助攻击者快速定位版本与文档入口，利于定向分析',
        'fix': '最小化 public settings 返回字段，移除 version/doc_url 等非前端必需字段'
    },
    {
        'key': '缺失安全响应头',
        'patterns': [r'missing-security-headers', r'Strict-Transport-Security', r'Permissions-Policy', r'Cross-Origin-'],
        'priority': 'P2',
        'category': 'HTTP 安全基线',
        'why': '会扩大浏览器端攻击面，但通常可快速批量修复',
        'fix': '在 Nginx 或 Cloudflare 层统一补充 HSTS、Permissions-Policy、COEP、COOP、CORP 等头'
    },
    {
        'key': 'SSH 弱算法',
        'patterns': [r'ssh-cbc-mode-ciphers', r'ssh-diffie-hellman-logjam', r'ssh-weakkey-exchange-algo', r'ssh-sha1-hmac-algo'],
        'priority': 'P2',
        'category': '服务加固',
        'why': '属于典型低风险硬化项，建议统一升级 SSH 配置',
        'fix': '禁用 CBC、弱 DH 和 SHA1 HMAC，采用现代 KEX/Cipher/HMAC 套件'
    },
    {
        'key': 'favicon / 技术栈指纹',
        'patterns': [r'favicon-detect', r'tech-detect', r'clawdbot-control-panel', r'OpenClaw Control'],
        'priority': 'P3',
        'category': '指纹暴露',
        'why': '有助于攻击者识别技术栈，但一般不构成直接可利用风险',
        'fix': '替换默认 favicon，减少产品特征暴露；必要时统一页面标题/品牌信息'
    },
    {
        'key': 'WAF / Cloudflare 指纹',
        'patterns': [r'waf-detect', r'tech-detect:cloudflare', r'Cloudflare'],
        'priority': 'P4',
        'category': '信息项',
        'why': '通常属于正常暴露，不建议作为优先修复项',
        'fix': '通常无需修复，仅用于资产画像'
    },
]

hits = []
for rule in rules:
    found = any(re.search(p, inp, re.I) for p in rule['patterns'])
    if found:
        hits.append(rule)

priority_order = {'P1': 1, 'P2': 2, 'P3': 3, 'P4': 4}
hits.sort(key=lambda x: priority_order[x['priority']])

with out.open('w', encoding='utf-8') as f:
    f.write(f"# 修复优先级报告 — {name}\n\n")
    f.write(f"> 日期: {Path('/bin/date').exists() and '' or ''}{''}")
    f.write(f"> 生成工具: prioritize-findings v{ver}\n\n")
    f.write("## 1. 优先级排序\n\n")
    if not hits:
        f.write("未识别到需要排序的发现项。\n")
    else:
        f.write("| 优先级 | 类别 | 问题 | 为什么先修 | 建议 |\n")
        f.write("|--------|------|------|------------|------|\n")
        for h in hits:
            f.write(f"| {h['priority']} | {h['category']} | {h['key']} | {h['why']} | {h['fix']} |\n")
        f.write("\n")
        f.write("## 2. 修复顺序建议\n\n")
        last = None
        for h in hits:
            if h['priority'] != last:
                f.write(f"### {h['priority']}\n\n")
                last = h['priority']
            f.write(f"- **{h['key']}**：{h['fix']}\n")
        f.write("\n## 3. 说明\n\n")
        f.write("- P1: 影响鉴权/账户安全/加密基线，优先立刻处理\n")
        f.write("- P2: 中短期应完成的配置或暴露面修复\n")
        f.write("- P3: 低风险硬化项\n")
        f.write("- P4: 信息项，通常不作为修复优先级\n")
print(out)
PY

echo "[OK] 优先级报告已生成: $OUTFILE"
