#!/bin/bash
# 深度JS挖掘和分析

echo "=== 深度JS挖掘 ==="
echo ""

OUTPUT_DIR="/root/.openclaw/workspace/memory/js-mining-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUTPUT_DIR"

# ============================================
# 1. 下载并分析所有JS文件
# ============================================
echo "[步骤1] 下载主页并提取JS文件"
echo "================================"

main_page=$(curl -s "https://www.baimaojianghu.com")

# 提取所有JS文件URL
js_urls=$(echo "$main_page" | grep -oP 'src="[^"]+\.js[^"]*"' | cut -d'"' -f2 | sort -u)

echo "发现JS文件:"
echo "$js_urls"

js_count=0

for js_url in $js_urls; do
  # 补全URL
  if [[ "$js_url" != http* ]]; then
    js_url="https://www.baimaojianghu.com$js_url"
  fi
  
  ((js_count++))
  
  echo ""
  echo "[$js_count] 分析: $js_url"
  
  # 下载JS文件
  js_file="$OUTPUT_DIR/js_${js_count}.js"
  curl -s "$js_url" -o "$js_file"
  
  if [[ -f "$js_file" ]]; then
    file_size=$(wc -c < "$js_file")
    echo "  大小: $file_size bytes"
    
    # 搜索敏感信息
    echo "  搜索敏感信息..."
    
    # API密钥
    if grep -qi "api[_-]key\|apikey\|secret[_-]key\|access[_-]key" "$js_file"; then
      echo "  🚨 可能包含API密钥"
      grep -i "api[_-]key\|apikey\|secret[_-]key\|access[_-]key" "$js_file" | head -3
    fi
    
    # Token/密码
    if grep -qi "token\|password\|passwd" "$js_file"; then
      echo "  ⚠️ 包含token/password关键字"
    fi
    
    # API端点
    api_endpoints=$(grep -oP '"/[a-zA-Z0-9/_-]+/[a-zA-Z0-9/_-]+"' "$js_file" | sort -u | head -10)
    if [[ -n "$api_endpoints" ]]; then
      echo "  发现API端点:"
      echo "$api_endpoints" | head -5
    fi
    
    # 域名/URL
    domains=$(grep -oP 'https?://[a-zA-Z0-9.-]+' "$js_file" | sort -u)
    if [[ -n "$domains" ]]; then
      echo "  发现域名:"
      echo "$domains" | head -5
    fi
    
    # 注释中的信息
    comments=$(grep -oP '//.*|/\*.*?\*/' "$js_file" | head -5)
    if [[ -n "$comments" ]]; then
      echo "  发现注释:"
      echo "$comments" | head -3
    fi
  fi
done

echo ""
echo "总共分析了 $js_count 个JS文件"

# ============================================
# 2. 分析API端点
# ============================================
echo ""
echo ""
echo "[步骤2] 提取所有API端点"
echo "================================"

all_endpoints=$(cat "$OUTPUT_DIR"/*.js 2>/dev/null | grep -oP '"/index\.php/[^"]+"|"/api/[^"]+"' | sort -u)

echo "发现的API端点:"
echo "$all_endpoints" | head -20

# 保存端点列表
echo "$all_endpoints" > "$OUTPUT_DIR/api_endpoints.txt"

echo ""
echo "测试未授权访问的端点..."

API_BASE="https://jhapi.baimaojianghu.com"

# 测试一些端点
test_count=0
found_count=0

for endpoint in $(echo "$all_endpoints" | head -10); do
  endpoint=$(echo "$endpoint" | tr -d '"')
  
  ((test_count++))
  
  result=$(curl -s "$API_BASE$endpoint" --max-time 3 2>&1)
  
  if [[ -n "$result" ]] && echo "$result" | jq -e '.' >/dev/null 2>&1; then
    code=$(echo "$result" | jq -r '.code // "N/A"')
    
    if [[ "$code" != "401" ]] && [[ "$code" != "403" ]]; then
      echo "  可访问: $endpoint (code=$code)"
      ((found_count++))
    fi
  fi
done

echo ""
echo "测试了 $test_count 个端点，发现 $found_count 个可访问"

# ============================================
# 3. 搜索硬编码凭据
# ============================================
echo ""
echo ""
echo "[步骤3] 搜索硬编码凭据"
echo "================================"

echo "搜索模式: 密码、密钥、Token..."

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    # 搜索可能的凭据
    creds=$(grep -iE 'password.*=.*["\047][^"\047]{6,}["\047]|token.*=.*["\047][^"\047]{20,}["\047]|secret.*=.*["\047][^"\047]{10,}["\047]' "$js_file")
    
    if [[ -n "$creds" ]]; then
      echo ""
      echo "🚨 在 $(basename $js_file) 中发现可能的凭据:"
      echo "$creds" | head -3
    fi
  fi
done

# ============================================
# 4. 分析WebSocket连接
# ============================================
echo ""
echo ""
echo "[步骤4] 搜索WebSocket连接"
echo "================================"

ws_found=false

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    if grep -q "WebSocket\|ws://\|wss://" "$js_file"; then
      echo "发现WebSocket连接在: $(basename $js_file)"
      grep -i "WebSocket\|ws://\|wss://" "$js_file" | head -3
      ws_found=true
    fi
  fi
done

if [[ "$ws_found" == "false" ]]; then
  echo "✓ 未发现WebSocket连接"
fi

# ============================================
# 5. 搜索调试代码
# ============================================
echo ""
echo ""
echo "[步骤5] 搜索调试代码"
echo "================================"

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    # 搜索console.log
    debug_count=$(grep -c "console\.log\|console\.debug\|debugger" "$js_file" 2>/dev/null || echo 0)
    
    if [[ $debug_count -gt 0 ]]; then
      echo "$(basename $js_file): $debug_count 个调试语句"
      
      # 显示一些调试内容
      grep "console\.log" "$js_file" | head -2
    fi
  fi
done

# ============================================
# 6. 分析前端路由
# ============================================
echo ""
echo ""
echo "[步骤6] 分析前端路由"
echo "================================"

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    # 搜索路由定义
    routes=$(grep -oP 'path:\s*["\047][^"\047]+["\047]|route:\s*["\047][^"\047]+["\047]' "$js_file" | head -10)
    
    if [[ -n "$routes" ]]; then
      echo ""
      echo "在 $(basename $js_file) 中发现路由:"
      echo "$routes"
    fi
  fi
done

# ============================================
# 7. 搜索加密/解密函数
# ============================================
echo ""
echo ""
echo "[步骤7] 搜索加密/解密函数"
echo "================================"

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    if grep -qi "encrypt\|decrypt\|crypto\|aes\|rsa\|md5\|sha" "$js_file"; then
      echo ""
      echo "在 $(basename $js_file) 中发现加密相关代码"
      grep -i "encrypt\|decrypt\|crypto" "$js_file" | head -3
    fi
  fi
done

# ============================================
# 8. 提取配置信息
# ============================================
echo ""
echo ""
echo "[步骤8] 提取配置信息"
echo "================================"

for js_file in "$OUTPUT_DIR"/*.js; do
  if [[ -f "$js_file" ]]; then
    # 搜索配置对象
    config=$(grep -oP 'config\s*=\s*\{[^}]+\}|baseURL:\s*["\047][^"\047]+["\047]' "$js_file" | head -5)
    
    if [[ -n "$config" ]]; then
      echo ""
      echo "在 $(basename $js_file) 中发现配置:"
      echo "$config"
    fi
  fi
done

# ============================================
# 总结
# ============================================
echo ""
echo ""
echo "=== JS挖掘完成 ==="
echo "输出目录: $OUTPUT_DIR"
echo ""

echo "发现总结:"
echo "================================"
echo "- JS文件数量: $js_count"
echo "- API端点: $(wc -l < "$OUTPUT_DIR/api_endpoints.txt" 2>/dev/null || echo 0)"
echo "- 可访问端点: $found_count"
echo ""

if ls "$OUTPUT_DIR"/*.js >/dev/null 2>&1; then
  echo "所有JS文件已保存到: $OUTPUT_DIR"
  echo "可以进一步手动分析"
fi
