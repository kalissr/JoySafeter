#!/usr/bin/env bash
# JS端点发现 - 提取JavaScript文件中的隐藏端点
# 用法: ./asset-js-endpoints.sh <target_url> [output_dir]
# 示例: ./asset-js-endpoints.sh https://example.com ./results

set -e

TARGET_URL="$1"
OUTPUT_DIR="${2:-./js-endpoints-$(date +%Y%m%d-%H%M%S)}"

# 检查参数
if [[ -z "$TARGET_URL" ]]; then
    echo "❌ 用法: $0 <target_url> [output_dir]"
    echo "示例: $0 https://example.com ./results"
    exit 1
fi

# 创建输出目录
mkdir -p "$OUTPUT_DIR"

echo "🔍 JS端点发现 - Target: $TARGET_URL"
echo "📁 输出目录: $OUTPUT_DIR"
echo ""

# 阶段1: 单域名JS文件枚举
echo "[阶段1] 枚举目标域名的所有JS文件..."
linkfinder -i "$TARGET_URL" -d -o "$OUTPUT_DIR/domain_endpoints.html" 2>&1 | grep -v "^\[" || true

# 阶段2: 提取发现的端点（纯文本格式）
echo "[阶段2] 提取端点列表..."
linkfinder -i "$TARGET_URL" -d -o cli 2>/dev/null > "$OUTPUT_DIR/endpoints.txt" || true

# 阶段3: 筛选高价值端点（API、admin、config等）
echo "[阶段3] 筛选高价值端点..."
grep -E "^/(api|admin|config|auth|user|upload|download|v1|v2|graphql)" "$OUTPUT_DIR/endpoints.txt" 2>/dev/null > "$OUTPUT_DIR/high-value.txt" || true
grep -Ei "\.(json|php|asp|jsp|jsvc|do)" "$OUTPUT_DIR/endpoints.txt" 2>/dev/null >> "$OUTPUT_DIR/high-value.txt" || true

# 阶段4: 去重排序
echo "[阶段4] 去重排序..."
sort -u "$OUTPUT_DIR/endpoints.txt" -o "$OUTPUT_DIR/endpoints.txt"
sort -u "$OUTPUT_DIR/high-value.txt" -o "$OUTPUT_DIR/high-value.txt" 2>/dev/null || true

# 统计
TOTAL=$(wc -l < "$OUTPUT_DIR/endpoints.txt" 2>/dev/null || echo "0")
HIGH_VALUE=$(wc -l < "$OUTPUT_DIR/high-value.txt" 2>/dev/null || echo "0")

echo ""
echo "✅ 发现完成！"
echo "   - 总端点数: $TOTAL"
echo "   - 高价值端点: $HIGH_VALUE"
echo ""
echo "📄 输出文件:"
echo "   - $OUTPUT_DIR/endpoints.txt (所有端点)"
echo "   - $OUTPUT_DIR/high-value.txt (高价值端点)"
echo "   - $OUTPUT_DIR/domain_endpoints.html (HTML报告)"
