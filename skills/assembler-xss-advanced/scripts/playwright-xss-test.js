const { chromium } = require('playwright');

(async () => {
  console.log('=== Playwright XSS验证 ===\n');
  
  const browser = await chromium.launch({
    headless: true,
    args: ['--no-sandbox', '--disable-setuid-sandbox']
  });
  
  const context = await browser.newContext({
    userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'
  });
  
  const page = await context.newPage();
  
  // 监听console消息
  page.on('console', msg => {
    console.log(`[Console ${msg.type()}]:`, msg.text());
  });
  
  // 监听alert
  let alertTriggered = false;
  page.on('dialog', async dialog => {
    console.log(`\n🚨🚨🚨 XSS触发！Alert: ${dialog.message()}\n`);
    alertTriggered = true;
    await dialog.accept();
  });
  
  // 监听网络请求
  const imageRequests = [];
  page.on('request', request => {
    if (request.url().includes('69b134aab5ae01') || request.url().includes('baimaojianghu-1252436662')) {
      imageRequests.push({
        url: request.url(),
        method: request.method(),
        headers: request.headers()
      });
    }
  });
  
  page.on('response', async response => {
    if (response.url().includes('69b134aab5ae01')) {
      console.log(`\n[图片响应]`);
      console.log(`URL: ${response.url()}`);
      console.log(`Status: ${response.status()}`);
      console.log(`Content-Type: ${response.headers()['content-type']}`);
      
      try {
        const body = await response.text();
        if (body.includes('<script>')) {
          console.log('🚨 响应包含script标签！');
          console.log('内容:', body.substring(0, 500));
        }
      } catch (e) {
        // 忽略
      }
    }
  });
  
  try {
    // 测试1: 访问包含SVG的帖子
    console.log('[测试1] 访问帖子页面...');
    
    // 先登录
    await page.goto('https://www.baimaojianghu.com');
    await page.evaluate((token) => {
      localStorage.setItem('token', token);
    }, 'eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqaWFuZ2h1IiwiYXVkIjoiYXBwIiwiaWF0IjoxNzczMjE5MDY2LCJuYmYiOjE3NzMyMTkwNjYsImV4cCI6MTc3MzgyMzg2NiwidWlkIjo4ODg4fQ.jJHbt5uq3GPt4wa03JzhQKoEWkAlZGayN8Vrp-kssgY');
    
    // 创建测试帖子
    const response = await page.evaluate(async () => {
      const res = await fetch('https://jhapi.baimaojianghu.com/index.php/index/post/create', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'token': localStorage.getItem('token')
        },
        body: JSON.stringify({
          title: '【XSS测试】请勿回复',
          content: '![test](https://baimaojianghu-1252436662.cos.ap-chengdu.myqcloud.com/uploads/20260311/8888_69b134aab5ae01.35191036/image.png)',
          type: 'tech',
          list_section: 'tech'
        })
      });
      return await res.json();
    });
    
    const postId = response.data.id;
    console.log(`✓ 帖子创建成功: ID=${postId}\n`);
    
    // 访问帖子
    await page.goto(`https://www.baimaojianghu.com/post/${postId}`);
    await page.waitForTimeout(3000);
    
    console.log('\n[图片请求记录]');
    imageRequests.forEach((req, i) => {
      console.log(`\n请求 ${i + 1}:`);
      console.log(`  URL: ${req.url}`);
      console.log(`  Method: ${req.method}`);
      console.log(`  Referer: ${req.headers.referer || '无'}`);
    });
    
    // 检查DOM
    console.log('\n[DOM检查]');
    const imgTags = await page.$$eval('img', imgs => 
      imgs.filter(img => img.src.includes('69b134aab5ae01')).map(img => ({
        src: img.src,
        alt: img.alt
      }))
    );
    console.log('img标签:', imgTags);
    
    const objectTags = await page.$$eval('object', objs => 
      objs.filter(obj => obj.data.includes('69b134aab5ae01')).map(obj => ({
        data: obj.data,
        type: obj.type
      }))
    );
    console.log('object标签:', objectTags);
    
    // 等待可能的XSS触发
    await page.waitForTimeout(2000);
    
    if (alertTriggered) {
      console.log('\n✓ XSS成功触发！');
    } else {
      console.log('\n✗ XSS未触发');
    }
    
    // 删除测试帖子
    await page.evaluate(async (postId) => {
      await fetch('https://jhapi.baimaojianghu.com/index.php/index/post/delete', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'token': localStorage.getItem('token')
        },
        body: JSON.stringify({ id: postId })
      });
    }, postId);
    
    console.log(`\n✓ 测试帖子已删除`);
    
  } catch (error) {
    console.error('错误:', error.message);
  }
  
  await browser.close();
  
  console.log('\n=== 测试完成 ===');
})();
