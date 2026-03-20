const puppeteer = require('puppeteer');

(async () => {
  console.log('=== 验证存储型XSS ===\n');
  
  const browser = await puppeteer.launch({
    headless: true,
    args: ['--no-sandbox', '--disable-setuid-sandbox']
  });
  
  const page = await browser.newPage();
  
  // 监听对话框（alert）
  let alertTriggered = false;
  page.on('dialog', async dialog => {
    console.log('🚨🚨🚨 XSS触发！Alert内容:', dialog.message());
    alertTriggered = true;
    await dialog.accept();
  });
  
  // 监听控制台错误
  page.on('console', msg => {
    if (msg.type() === 'error') {
      console.log('控制台错误:', msg.text());
    }
  });
  
  try {
    console.log('访问包含XSS的帖子 (ID=219)...');
    
    // 访问帖子详情页
    await page.goto('https://www.baimaojianghu.com/post/219', {
      waitUntil: 'networkidle0',
      timeout: 30000
    });
    
    console.log('✓ 页面加载完成');
    
    // 等待一下看是否触发alert
    await page.waitForTimeout(3000);
    
    // 获取页面内容
    const content = await page.content();
    
    // 检查XSS payload是否存在
    if (content.includes('<script>alert(1)</script>')) {
      console.log('⚠️ XSS payload存在于HTML中');
    }
    
    if (content.includes('<img src=x onerror=alert(1)>')) {
      console.log('⚠️ img onerror payload存在于HTML中');
    }
    
    // 检查是否被转义
    if (content.includes('&lt;script&gt;') || content.includes('&lt;img')) {
      console.log('✓ XSS payload已被转义');
    }
    
    // 截图
    await page.screenshot({ path: '/root/.openclaw/workspace/memory/xss-test.png' });
    console.log('✓ 截图已保存');
    
    console.log('\n结果:');
    if (alertTriggered) {
      console.log('🚨🚨🚨 存储型XSS已确认！Alert被触发！');
      console.log('CVSS: 8.5 (High)');
    } else {
      console.log('✓ XSS未触发');
      console.log('可能原因:');
      console.log('1. 前端使用了安全的渲染方式');
      console.log('2. 内容被转义');
      console.log('3. CSP策略阻止');
    }
    
  } catch (error) {
    console.log('✗ 测试失败:', error.message);
  }
  
  await browser.close();
})();
