// Run with SOULO_PLAYWRIGHT_MODULE=/path/to/playwright node scripts/tests/test_orbit_scrolling.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.SOULO_PLAYWRIGHT_MODULE || 'playwright');
const template = path.resolve(__dirname, '../../examples/home/orbit.html');

async function check(page) {
  page.setDefaultTimeout(4000);
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.route('**/*', route => route.request().url() === 'https://orbit.test/'
    ? route.fulfill({path: template, contentType: 'text/html;charset=utf-8'}) : route.abort());
  await page.addInitScript(() => {
    // Keep two responses in the same millisecond to expose stale ranking renders.
    const now = Date.now();
    Date.now = () => now;
    let batch = 0;
    window.fetch = async url => ({
      ok: true,
      text: async () => 's-data:' + JSON.stringify({data: {cards: [{
        content: Array.from({length: 30}, (_, i) => ({word: 'Headline ' + i}))
      }]}}) + '-->',
      json: async () => {
        if (!url.includes('iesdouyin')) throw Error('offline');
        return {active_time: new Date(now+28800000).toISOString().slice(0,19),
                word_list: [{word: 'Batch ' + ++batch}]};
      }
    });
    window.rootScrolls = 0;
    window.addEventListener('scroll', () => window.rootScrolls++);
  });
  const cdp = await page.context().newCDPSession(page);
  const touch = (type, point) => cdp.send('Input.dispatchTouchEvent', {
    type: 'touch' + type, touchPoints: point ? [{id:1, ...point}] : []
  });
  const start = async () => {
    await page.goto('https://orbit.test/');
    await page.waitForSelector('#hotItems li');
  };
  async function swipe(selector, dx, dy, hold = false) {
    const box = await page.locator(selector).boundingBox();
    const x = box.x + box.width * 0.5, y = box.y + box.height * 0.5;
    await touch('Start', {x, y});
    if (hold) await page.waitForSelector('#grid .lift');
    for (let i = 1; i <= 12; i++) await touch('Move', {x: x+dx*i/12, y: y+dy*i/12});
    await touch('End');
  }

  await start();
  await page.getByText('抖音', {exact:true}).first().click();
  await page.getByText('Batch 1').waitFor();
  await page.getByRole('button', {name:'刷新抖音热榜'}).click();
  assert.equal(await page.locator('#hotItems li span').textContent(), 'Batch 2');
  await page.getByText('微博', {exact:true}).first().click();
  await page.getByText(/暂时无法获取/).waitFor();
  await page.getByText('抖音', {exact:true}).first().click();
  await page.getByText('Batch 2').waitFor();

  for (const selector of ['#hotItems', '.weather', '[data-id=l0]']) {
    await start();
    await swipe(selector, 0, -200);
    await page.waitForFunction(() => document.querySelector('main').scrollTop > 80);
    assert.deepEqual(await page.evaluate(() => [
      scrollY, document.querySelector('#hotItems').scrollTop, !!document.querySelector('.lift,dialog[open]')
    ]), [0, 0, false]);
    assert.ok(await page.evaluate(() => rootScrolls <= 1));
  }

  await start();
  await swipe('#hotItems', -150, 0);
  await page.waitForFunction(() => document.querySelector('#hotItems').scrollLeft > 100);
  assert.equal(await page.locator('main').evaluate(el => el.scrollTop), 0);
  // Hold must display the menu before release, never synthesize a tap into it.
  const site = page.locator('[data-id=l0]');
  const box = await site.boundingBox();
  const center = {x:box.x+box.width/2, y:box.y+box.height/2};
  const menu = page.locator('#quick');
  await touch('Start', center);
  await menu.waitFor();
  await touch('End');
  // iOS may retarget the compatibility click after the modal opens.
  await menu.evaluate(dialog => {
    for (const target of [dialog, dialog.querySelector('button')]) {
      target.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true, detail:1}));
    }
  });
  assert.equal(await menu.isVisible(),true);
  await page.waitForTimeout(540);
  assert.equal(await menu.isVisible(),true);
  const bounds = await menu.boundingBox();
  assert.ok(bounds.y >= box.y + box.height || bounds.y + bounds.height <= box.y);
  await menu.getByText('编辑图标').tap();
  assert.equal(await page.getByLabel('名称',{exact:true}).inputValue(), '淘宝');
  await page.locator('#close').tap();
  await touch('Start',center);
  await menu.waitFor();
  await touch('Cancel');
  await menu.waitFor({state:'hidden'});
  await touch('Start',center);
  await menu.waitFor();
  await touch('End');
  await page.touchscreen.tap(8, 50);
  await menu.waitFor({state:'hidden'});
  assert.equal(page.url(),'https://orbit.test/');
  await start();
  await swipe('.weather', 180, 0, true);
  await page.waitForSelector('#grid > [data-id=date]:first-child');
  await start();
  assert.equal(await page.locator('.slot').first().getAttribute('data-id'), 'date');
  await swipe('.paper', 0, -200);
  await page.waitForFunction(() => document.querySelector('main').scrollTop > 80);
  assert.deepEqual(errors, []);
}

(async () => {
  const browser = await chromium.launch({executablePath: process.env.SOULO_CHROME_PATH, args:['--no-proxy-server']});
  try {
    await check(await browser.newPage({viewport:{width:390,height:844},isMobile:true,hasTouch:true}));
    console.log('Orbit touch scrolling, sorting and hot list refresh passed');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
