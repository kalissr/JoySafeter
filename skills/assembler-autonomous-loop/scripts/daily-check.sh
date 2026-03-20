#!/bin/bash
# daily-check.sh — 每日服务器健康检查
# 产出: 一行一项，异常标 [WARN]，正常标 [OK]
# 支持定时执行，输出落到 workspace/memory/health/

OUTDIR="/root/.openclaw/workspace/memory/health"
mkdir -p "$OUTDIR"
OUTFILE="$OUTDIR/$(date '+%Y-%m-%d').txt"

{
echo "=== 服务器健康检查 $(date '+%Y-%m-%d %H:%M:%S UTC') ==="

# 1. 磁盘使用率（>80% 告警）
echo ""
echo "--- 磁盘 ---"
df -h / | awk 'NR==2 {
  gsub(/%/,"",$5);
  if ($5 > 80) printf "[WARN] 根分区 %s 已用 (阈值80%%)\n", $5"%";
  else printf "[OK] 根分区 %s 已用\n", $5"%";
}'

# 2. 内存使用率（>85% 告警）
echo ""
echo "--- 内存 ---"
free -m | awk 'NR==2 {
  pct=int($3/$2*100);
  if (pct > 85) printf "[WARN] 内存 %d%% 已用 (%dMB/%dMB)\n", pct, $3, $2;
  else printf "[OK] 内存 %d%% 已用 (%dMB/%dMB)\n", pct, $3, $2;
}'

# 3. 系统负载
echo ""
echo "--- 负载 ---"
nproc_count=$(nproc)
load1=$(cat /proc/loadavg | awk '{print $1}')
echo "$load1 $nproc_count" | awk '{
  if ($1 > $2) printf "[WARN] 1分钟负载 %s (CPU核数 %s)\n", $1, $2;
  else printf "[OK] 1分钟负载 %s (CPU核数 %s)\n", $1, $2;
}'

# 4. OpenClaw 进程
echo ""
echo "--- 服务 ---"
if pgrep -f "openclaw" > /dev/null 2>&1; then
  echo "[OK] OpenClaw 运行中"
else
  echo "[WARN] OpenClaw 未检测到"
fi

# 5. Nginx
if command -v nginx &> /dev/null; then
  if systemctl is-active nginx &> /dev/null; then
    echo "[OK] Nginx 运行中"
  else
    echo "[WARN] Nginx 未运行"
  fi
fi

# 6. 最近登录（安全相关）
echo ""
echo "--- 最近登录 ---"
last -n 3 -w 2>/dev/null || echo "无法获取登录记录"

echo ""
echo "=== 检查完成 ==="
} | tee "$OUTFILE"
