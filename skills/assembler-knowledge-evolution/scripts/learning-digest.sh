#!/usr/bin/env bash
set -euo pipefail

OUTDIR="/root/.openclaw/workspace/memory/learning"
DATE_TAG="$(date '+%Y-%m-%d')"
OUTFILE="$OUTDIR/$DATE_TAG.md"
TEMPLATE="$OUTDIR/TEMPLATE.md"

mkdir -p "$OUTDIR"

if [ -f "$OUTFILE" ]; then
  echo "[INFO] 已存在: $OUTFILE"
  exit 0
fi

if [ -f "$TEMPLATE" ]; then
  cp "$TEMPLATE" "$OUTFILE"
  sed -i "0,/YYYY-MM-DD/s//${DATE_TAG}/" "$OUTFILE"
else
  cat > "$OUTFILE" <<EOF2
# 学习摘要 $DATE_TAG

## 今日学习概览

- 学习条目数:
- 高可信度条目数:
- 值得复现条目数:
- 值得写入长期记忆条目数:
EOF2
fi

echo "[OK] 已创建学习摘要文件: $OUTFILE"
