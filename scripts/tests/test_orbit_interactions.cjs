// SOULO_PLAYWRIGHT_MODULE=/path/to/playwright node scripts/tests/test_orbit_interactions.cjs
const {chromium} = require(process.env.SOULO_PLAYWRIGHT_MODULE || 'playwright');
const assert = require('node:assert/strict');
const path = require('node:path');

async function check(page) {
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  page.setDefaultTimeout(3000);
  await page.route('**/*', r => r.request().url() === 'https://orbit.test/'
    ? r.fulfill({contentType:'text/html',path:path.resolve(__dirname,'../../examples/home/orbit.html')})
    : r.abort());
  await page.addInitScript(() => {
    window.lookups = 0;
    Object.defineProperty(navigator,'geolocation',{value:{
      getCurrentPosition(ok,fail) {
        if (++lookups===1) fail({code:1,message:'Permission denied'});
        else ok({coords:{latitude:30.65,longitude:104.08}});
      }
    }});
    window.fetch = async url => {
      if (!url.startsWith('https://aviationweather.gov/')) throw Error('offline');
      window.lastWeather = url;
      return {ok:true,json:async()=>[{icaoId:'TEST',temp:0,lat:30.6,lon:104,obsTime:Date.now()/1000}]};
    };
  });
  await page.goto('https://orbit.test/');
  const tap = s => page.locator(s).tap();
  const command = name => page.getByRole('button',{name,exact:true}).tap();
  await tap('[data-id=weather]');
  assert.equal(await page.evaluate(()=>lookups),0);
  await tap('#panel .ok');
  assert.match(await page.locator('#statusWeather').textContent(),/系统设置/);
  await tap('#panel .ok');
  await page.getByText('0°',{exact:true}).waitFor();
  assert.equal(await page.evaluate(()=>lastWeather.split('bbox=')[1]),'29.75,103.00,31.75,105.00');
  await tap('#close');
  await tap('#prefs');
  await command('夜色');
  assert.equal(await page.locator('#art').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(9, 15, 43)');
  await page.evaluate(() => {
    window.changes=0;
    new MutationObserver(rs=>{changes+=rs.length}).observe(document.querySelector('#grid'),{childList:true});
    for(let i=0;i<10;i++){
      document.getElementById('toggle').click();
      document.getElementById('fold').click();
    }
  });
  await page.locator('#rail').waitFor({state:'hidden'});
  assert.equal(await page.evaluate(()=>changes),0);
  assert.ok(!await page.locator('#rail').isVisible());
  await tap('#prefs');
  await command('编辑与排序');
  await tap('[data-id=l0]');
  await page.getByLabel('名称',{exact:true}).fill('有趣');
  const url = page.locator('#panel input[type=url]');
  await url.fill('javascript:alert(1)');
  await command('保存');
  await page.getByText('请填写有效的网址').waitFor();
  await url.fill('example.org');
  await page.getByPlaceholder(/图标文字/).fill('星');
  await command('保存');
  await tap('.tools [data-tool=wave]');
  await page.getByLabel('名称',{exact:true}).fill('音频');
  await url.fill('example.com/audio');
  await command('保存');
  await tap('#finish');
  await page.reload();
  const card = page.locator('[data-id=l0]');
  assert.equal(await card.getAttribute('href'),'https://example.org/');
  assert.equal(await card.locator('.face').innerText(),'星');
  assert.equal(await page.locator('.tools [data-tool=wave]').getAttribute('href'),'https://example.com/audio');
  await tap('#prefs');
  await command('编辑与排序');
  await card.tap();
  await command('恢复默认');
  await tap('#finish');
  assert.equal(await card.getAttribute('href'),'https://www.taobao.com/');
  const openMenu = async target => {
    await target.click({button:'right'});
    await page.locator('#quick').waitFor();
  };
  await openMenu(card);
  await command('隐藏');
  await page.reload();
  assert.equal(await card.count(), 0);
  await tap('[data-id=add]');
  await command('显示或隐藏项目');
  await page.getByRole('checkbox',{name:'淘宝',exact:true}).check();
  await tap('#panel .ok');
  await card.waitFor();
  await tap('[data-id=add]');
  await command('添加文件夹');
  await page.getByLabel('文件夹名称').fill('旅行清单');
  await command('保存');
  await tap('#close');
  await tap('[data-id=add]');
  await command('添加网站');
  await page.getByLabel('网站名称').fill('周末出行');
  await url.fill('example.org/trip');
  await command('保存');
  const trip = page.locator('#grid [aria-label="周末出行"]');
  const folder = page.locator('#grid [aria-label="旅行清单"]');
  await openMenu(trip);
  await command('移动到…');
  await command('主页 / 旅行清单');
  await page.reload();
  assert.equal(await trip.count(), 0);
  await folder.tap();
  assert.equal(await page.getByRole('link',{name:'周末出行'}).getAttribute('href'),'https://example.org/trip');
  await tap('#close');
  await openMenu(folder);
  await command('删除');
  await tap('#close');
  await folder.waitFor();
  await openMenu(folder);
  await command('删除');
  await tap('#panel .danger');
  await page.reload();
  assert.equal(await folder.count(), 0);
  assert.deepEqual(errors,[]);
}

(async () => {
  const browser = await chromium.launch({executablePath:process.env.SOULO_CHROME_PATH,args:['--no-proxy-server']});
  try {
    await check(await browser.newPage({viewport:{width:390,height:844},isMobile:true,hasTouch:true}));
    console.log('Orbit location, theme, rail reversals, editing, restore, hide, folders, move and delete passed');
  } finally {await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
