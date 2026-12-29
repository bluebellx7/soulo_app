/* Run against a local website server. See website/README.md. */
const assert = require('node:assert/strict');
const {chromium} = require(process.env.SOULO_PLAYWRIGHT_MODULE || 'playwright');
const base = process.env.SOULO_WEBSITE_URL || 'http://127.0.0.1:8765';
const errors = [];
const movieData = require('../../website/movies.json');
const magnetData = require('../../website/magnets.json');
const panData = require('../../website/pans.json');
const stockData = require('../../website/stocks.json');
const readingData = require('../../website/reading.json');
const musicData = require('../../website/music.json');
const overview = require('../templates/directory.json');

async function main() {
  const options = {headless: true};
  if (process.env.SOULO_CHROME_PATH) options.executablePath = process.env.SOULO_CHROME_PATH;
  const browser = await chromium.launch(options);
  try {
    const context = await browser.newContext({viewport: {width: 1440, height: 1000}, locale: 'zh-CN', colorScheme: 'light', permissions: ['clipboard-read','clipboard-write']});
    // Local QA must not send production analytics pageviews.
    await context.route('https://hm.baidu.com/**', route => route.abort());
    await context.route('https://api2.dkluge.com/api/soulo/custom-market/v1/works?**', route => route.fulfill({json:{items:[]}}));
    context.on('page', page => page.on('pageerror', error => errors.push(error.message)));
    const page = await context.newPage();
    await page.goto(base+'/movies.html');
    const total = await page.locator('.movie-card').count();
    assert.equal(total, movieData.sites.length);
    const visible = () => page.locator('.movie-card:visible').count();
    await page.locator('#movie-search').fill('PBKAN.COM');
    assert.equal(await visible(), 1);
    assert.match(await page.locator('.movie-card:visible h3').innerText(), /片吧影视/);
    await page.locator('#movie-search').fill('电影 下载');
    assert.ok(await visible() > 0);
    await page.locator('#movie-search').fill('this-site-does-not-exist');
    assert.equal(await visible(), 0);
    assert.ok(await page.locator('#movie-empty').isVisible());
    await page.locator('#reset-filters').click();
    assert.equal(await visible(), total);
    await page.locator('[data-category="anime"]').click();
    assert.equal(await visible(), movieData.sites.filter(site => site.category === 'anime').length);
    assert.equal(await page.locator('[data-section]:visible').count(), 1);
    await page.locator('[data-category="all"]').click();
    assert.equal(await page.locator('#favorite-picks').isVisible(), false);
    await page.locator('[data-favorite="pbkan"]').click();
    await page.locator('[data-favorite="6v"]').click();
    await page.locator('[data-favorite="y80s"]').click();
    assert.equal(await page.locator('#favorite-picks').isVisible(), true);
    assert.equal(await page.locator('#favorite-picks-grid .quick-pick').count(), 3);
    await page.locator('[data-favorite="6v"]').click();
    await page.locator('[data-favorite="y80s"]').click();
    assert.equal(await page.locator('#favorite-picks-grid .quick-pick').count(), 1);
    await page.locator('#show-favorites').click();
    assert.equal(await visible(), 1);
    await page.reload();
    assert.equal(await page.locator('[data-favorite="pbkan"]').getAttribute('aria-pressed'), 'true');
    assert.equal(await page.locator('#favorite-picks').isVisible(), true);
    await page.locator('#show-favorites').click();
    assert.equal(await visible(), 1);
    await page.locator('[data-favorite="pbkan"]').click();
    assert.equal(await page.locator('#favorite-picks').isVisible(), false);
    assert.equal(await visible(), 0);
    assert.match(await page.locator('#empty-title').innerText(), /喜欢的入口/);
    await page.locator('#reset-filters').click();
    await page.keyboard.press('/');
    assert.equal(await page.locator('#movie-search').evaluate(e => e === document.activeElement), true);
    await page.keyboard.type('影评');
    await page.keyboard.press('Escape');
    assert.equal(await visible(), total);
    assert.equal(await page.locator('html').getAttribute('data-resolved-theme'), 'dark');
    await page.locator('#theme-toggle').click();
    assert.equal(await page.locator('html').getAttribute('data-resolved-theme'), 'light');
    const lightBrandLogo = await page.locator('[data-shared-nav] .brand img').evaluate(img => {
      const style = getComputedStyle(img);
      return {borderWidth: style.borderTopWidth, filter: style.filter};
    });
    assert.equal(lightBrandLogo.borderWidth, '1px');
    assert.notEqual(lightBrandLogo.filter, 'none');
    await page.locator('#theme-toggle').click();
    assert.equal(await page.locator('html').getAttribute('data-resolved-theme'), 'dark');
    await page.reload();
    assert.equal(await page.locator('html').getAttribute('data-resolved-theme'), 'dark');
    const cardBackground = await page.locator('.movie-card').first().evaluate(e => getComputedStyle(e).backgroundColor);
    assert.equal(cardBackground, 'rgb(27, 28, 36)');
    const magnetUrls = new Set(magnetData.sites.map(site => site.url));
    const resourceTotal = new Set([...magnetData.sites, ...panData.sites].map(site => site.url)).size;
    await page.evaluate(() => {
      localStorage.setItem('soulo-magnet-favorites', JSON.stringify(['xcili', 'seedhub']));
      localStorage.setItem('soulo-pan-favorites', JSON.stringify(['pan-qianfan', 'seedhub-pan']));
    });
    const checkAlias = async alias => {
      await page.goto(base+'/'+alias);
      await page.waitForURL('**/directory.html#resources');
      assert.ok(await page.locator('#resources').isVisible());
      assert.equal(await page.locator('.directory-section:visible').count(), 1);
    };
    await checkAlias('magnets.html');
    await page.goto(base+'/resources.html#magnet');
    assert.equal(await page.locator('[data-resource-group="magnet"]').getAttribute('aria-pressed'), 'true');
    assert.equal(await visible(), magnetData.sites.length);
    assert.equal(await page.locator('[data-category="official"]').isVisible(), false);
    await checkAlias('pans.html');
    await page.goto(base+'/resources.html#cloud');
    assert.equal(await page.locator('[data-resource-group="cloud"]').getAttribute('aria-pressed'), 'true');
    assert.equal(await visible(), resourceTotal - magnetUrls.size);
    await checkAlias('pans.html#engine');
    await page.goto(base+'/resources.html#cloud-engine');
    assert.ok(await page.locator('#cloud-engine').isVisible());
    await page.goto(base+'/resources.html');
    assert.equal(await visible(), resourceTotal);
    await page.locator('#movie-search').fill('xcili.net');
    assert.equal(await visible(), 1);
    assert.equal(await page.locator('.movie-card:visible h3').innerText(), '无极磁链镜像');
    await page.locator('#movie-search').fill('qianfan.app');
    assert.equal(await visible(), 1);
    assert.match(await page.locator('.movie-card:visible h3').innerText(), /千帆搜索/);
    await page.locator('[data-resource-group="magnet"]').click();
    assert.equal(await visible(), 0);
    await page.locator('[data-resource-group="cloud"]').click();
    assert.equal(await visible(), 1);
    await page.locator('[data-category="official"]').click();
    assert.equal(await visible(), panData.sites.filter(site => site.category === 'official').length);
    await page.locator('[data-resource-group="magnet"]').click();
    await page.locator('[data-category="anime"]').click();
    assert.equal(await visible(), magnetData.sites.filter(site => site.category === 'anime').length);
    await page.locator('#show-favorites').click();
    assert.equal(await visible(), 3);
    assert.equal(await page.locator('#favorite-picks-grid .quick-pick').count(), 3);
    await page.locator('#show-favorites').click();
    assert.equal(await visible(), resourceTotal);
    await page.locator('[data-favorite="seedhub"]').click();
    await page.reload();
    assert.equal(await page.locator('[data-favorite="seedhub"]').getAttribute('aria-pressed'), 'false');
    assert.equal(await page.locator('#favorite-count').innerText(), '2');
    await page.locator('#movie-search').fill('SeedHub 夸克');
    assert.equal(await visible(), 1);
    await page.locator('#movie-search').fill('this-resource-does-not-exist');
    assert.equal(await visible(), 0);
    await page.locator('#reset-filters').click();
    assert.equal(await visible(), resourceTotal);
    await page.goto(base+'/stocks.html');
    assert.equal(await visible(), stockData.sites.length);
    assert.equal(await page.locator('.movie-card h3').first().innerText(), '牛盘盘');
    assert.equal(await page.locator('.movie-card-link').first().getAttribute('href'), 'https://niupanpan.com/');
    await page.locator('#movie-search').fill('NIUPANPAN.COM');
    assert.equal(await visible(), 1);
    assert.equal(await page.locator('.movie-card:visible h3').innerText(), '牛盘盘');
    await page.locator('#movie-search').clear();
    assert.equal(await page.locator('.movie-card .site-mark img').count(), stockData.sites.length);
    const stockImages = page.locator('.movie-card .site-mark img');
    await stockImages.evaluateAll(images => {
      for (const image of images) image.loading = 'eager';
    });
    await page.waitForFunction(() => [...document.querySelectorAll('.movie-card .site-mark img')].every(image => image.complete));
    const stockIcons = await stockImages.evaluateAll(async images => {
      await Promise.all(images.map(image => image.decode()));
      return images.map(image => ({src: image.getAttribute('src'), width: image.naturalWidth, height: image.naturalHeight}));
    });
    assert.ok(stockIcons.every(image => image.width > 0 && image.height > 0 && image.src.startsWith('images/stock-icons/')));
    await page.locator('[data-category="public-data"]').click();
    assert.equal(await visible(), stockData.sites.filter(site => site.category === 'public-data').length);
    assert.equal(await page.locator('.movie-category:visible h2').innerText(), '公共数据');
    await page.locator('#movie-search').fill('FRED 利率');
    assert.equal(await visible(), 1);
    assert.equal(await page.locator('.movie-card:visible h3').innerText(), 'FRED 经济数据');
    await page.locator('#language-toggle').click();
    assert.equal(await page.locator('main h1').innerText(), 'Stocks');
    assert.equal(await page.locator('#movie-search').getAttribute('placeholder'), 'Search sites, domains, or keywords');
    await page.locator('#language-toggle').click();
    await page.locator('[data-favorite="fred"]').click();
    await page.reload();
    await page.locator('#show-favorites').click();
    assert.equal(await visible(), 1);
    assert.equal(await page.locator('.movie-card:visible h3').innerText(), 'FRED 经济数据');
    for (const [kind, data, domain, category, first] of [
      ['reading', readingData, 'IBOOKS.ORG.CN', 'ebooks', 'ibooks'],
      ['music', musicData, 'GEQUBAO.COM', 'search', 'gequbao'],
    ]) {
      await page.goto(base+'/'+kind+'.html');
      assert.equal(await visible(), data.sites.length);
      assert.match(await page.locator('#results-meta').innerText(), kind === 'reading' ? /阅读网站/ : /音乐网站/);
      await page.evaluate(async () => {
        await Promise.all([...document.querySelectorAll('.site-mark img')].map(image => {
          const icon = new Image();
          icon.src = image.src;
          return icon.decode();
        }));
      });
      await page.locator('#movie-search').fill(domain);
      assert.equal(await visible(), 1);
      await page.locator('[data-category="'+category+'"]').click();
      assert.equal(await visible(), data.sites.filter(site => site.category === category).length);
      await page.locator('[data-category="all"]').click();
      await page.locator('[data-favorite="'+first+'"]').click();
      await page.reload();
      assert.equal(await page.locator('[data-favorite="'+first+'"]').getAttribute('aria-pressed'), 'true');
      await page.locator('#show-favorites').click();
      assert.equal(await visible(), 1);
      await page.locator('#language-toggle').click();
      assert.equal(await page.locator('.movie-card:visible h3').innerText(), data.sites.find(site => site.id === first).name_en);
      assert.equal(await page.locator('.nav-links a > svg:first-child').count(), 2);
      await page.locator('[data-favorite="'+first+'"]').click();
      assert.equal(await visible(), 0);
      assert.match(await page.locator('#empty-description').innerText(), kind === 'reading' ? /reading list/ : /listening list/);
      await page.locator('#reset-filters').click();
      assert.equal(await visible(), data.sites.length);
      assert.match(await page.locator('#results-meta').innerText(), kind === 'reading' ? /reading websites/ : /music & audio websites/);
      await page.locator('#movie-search').fill('no-such-website');
      assert.equal(await visible(), 0);
      assert.ok(await page.locator('#movie-empty').isVisible());
      await page.locator('#reset-filters').click();
      await page.locator('#language-toggle').click();
    }
    await page.goto(base+'/reading.html');
    await page.locator('[data-favorite="ibooks"]').click();
    await page.goto(base+'/music.html');
    assert.equal(await page.locator('#favorite-count').innerText(), '0');
    await page.locator('[data-favorite="gequbao"]').click();
    await page.goto(base+'/reading.html');
    assert.equal(await page.locator('[data-favorite="ibooks"]').getAttribute('aria-pressed'), 'true');
    await page.locator('[data-favorite="ibooks"]').click();
    await page.goto(base+'/music.html');
    assert.equal(await page.locator('[data-favorite="gequbao"]').getAttribute('aria-pressed'), 'true');
    await page.locator('[data-favorite="gequbao"]').click();
    await page.goto(base+'/');
    assert.equal(await page.locator('.nav-links a[href="#features"]').count(), 0);
    assert.equal(await page.locator('.nav-links a[href^="custom-market.html?v="]').innerText(), '自定义市场');
    const directoryLink = page.locator('.nav-links a[href="directory.html"]');
    assert.equal(await directoryLink.innerText(), '导航');
    await directoryLink.click();
    await page.waitForURL('**/directory.html');
    assert.equal(await directoryLink.getAttribute('aria-current'), 'page');
    const destinations = new Set([movieData, readingData, musicData, stockData, magnetData, panData]
      .flatMap(data => data.sites.map(site => site.url)));
    for (const section of overview) {
      for (const group of section.groups) for (const site of group.links || []) destinations.add(site.url);
    }
    const directoryLinks = page.locator('#sites .site-group a:visible');
    assert.equal(await directoryLinks.count(), destinations.size);
    assert.deepEqual(new Set(await directoryLinks.evaluateAll(links => links.map(a => a.getAttribute('href')))), destinations);
    const logos = directoryLinks.locator('.directory-icon img');
    assert.equal(await logos.count(), destinations.size);
    await logos.evaluateAll(images => Promise.all(images.map(image => {
      image.loading = 'eager';
      return image.decode();
    })));
    assert.equal(await page.locator('.guide-link').count(), 0);
    const platforms = page.locator('#movies .site-group').first().locator('.site-title > span');
    assert.deepEqual((await platforms.allTextContents()).slice(-2), ['Netflix', 'Disney+']);
    assert.equal(await platforms.first().innerText(), '哔哩哔哩');
    await page.locator('[data-filter="resources"]').click();
    assert.equal(await page.locator('.directory-section:visible').count(), 1);
    assert.ok(await page.locator('#resources').isVisible());
    assert.ok(await page.locator('#resources a[href="https://www.pbkan.com/"]').isVisible());
    assert.equal(await page.locator('#resources a[href*="netflix.com"]').count(), 0);
    await page.goBack();
    await page.waitForSelector('#movies:visible');
    assert.equal(await page.locator('.directory-heading, #directory-search').count(), 0);
    await page.locator('[data-filter="news"]').click();
    assert.equal(await directoryLinks.count(), 15);
    await page.locator('#language-toggle').click();
    assert.equal(await page.locator('html').getAttribute('lang'), 'en');
    assert.equal(await directoryLink.innerText(), 'Directory');
    assert.equal(await page.locator('h1').innerText(), 'Website directory');
    await page.locator('[data-filter="all"]').click();
    assert.equal(await directoryLinks.count(), destinations.size);
    await page.goto(base+'/movies.html');
    assert.equal(await directoryLink.getAttribute('aria-current'), 'location');
    await page.goto(base+'/sources.html');
    const sourceCount = await page.locator('.source-card').count();
    assert.equal(sourceCount, 85);
    await page.locator('#filterInput').fill('GitHub');
    assert.equal(await page.locator('.source-card:visible').count(), 1);
    await page.locator('#copyVisibleButton').click();
    const copied = JSON.parse(await page.evaluate(() => navigator.clipboard.readText()));
    assert.equal(copied.length, 1);
    assert.equal(copied[0].name, 'GitHub');
    assert.ok(copied[0].url.includes('%@'));
    assert.equal(await page.locator('#jsonPanel').getAttribute('open'), null);
    await page.locator('[data-source-category="academic"]').click();
    assert.equal(await page.locator('.source-card:visible').count(), 18);
    await page.locator('[data-category="academic"] .category-copy').click();
    assert.equal(JSON.parse(await page.evaluate(() => navigator.clipboard.readText())).length, 18);
    await page.locator('#filterInput').fill('PubMed');
    assert.equal(await page.locator('.source-card:visible').count(), 2);
    await page.locator('[data-category="academic"] .category-copy').click();
    assert.equal(JSON.parse(await page.evaluate(() => navigator.clipboard.readText())).length, 2);
    await page.locator('.source-card:visible .source-copy').first().click();
    const single = JSON.parse(await page.evaluate(() => navigator.clipboard.readText()));
    assert.equal(single.length, 1);
    assert.equal(single[0].name, 'PubMed');
    await page.locator('#filterInput').fill('google 通用');
    assert.equal(await page.locator('.source-card:visible').count(), 2);
    await page.locator('#filterInput').fill('missing-search-platform');
    assert.equal(await page.locator('.source-card:visible').count(), 0);
    assert.ok(await page.locator('#emptyState').isVisible());
    assert.ok(await page.locator('#copyVisibleButton').isDisabled());
    await page.locator('#source-reset').click();
    assert.equal(await page.locator('.source-card:visible').count(), sourceCount);
    const worksURL = 'https://api2.dkluge.com/api/soulo/custom-market/v1/works?**';
    const sample = {
      id:'cd581aab-7931-4f28-ae54-00ebaf9b3ed2', module:'home', version:1, name:'Garden',
      authorName:'Example', summary:'A quiet window', permissions:[], minSouloVersion:'1.2.37'
    };
    await page.route(worksURL, route => route.fulfill({json:{items:[sample]}}));
    const detailURL = 'https://api2.dkluge.com/api/soulo/custom-market/v1/works/' + sample.id;
    await page.route(detailURL, route => route.fulfill({json:sample}));
    await page.goto(base+'/custom-market.html');
    const nofollow = await page.evaluate(() => [
      'https://www.dkluge.com/', 'https://niupanpan.com/', 'https://www.niupanpan.com/',
      'https://dkluge.com.example.org/', 'https://example.org/?url=niupanpan.com', 'https://notdkluge.com/'
    ].map(url => souloOutboundRel(url).split(' ').includes('nofollow')));
    assert.deepEqual(nofollow, [false, false, false, true, true, true]);
    const workCard = page.locator('.market-card').filter({hasText:sample.name});
    await workCard.waitFor();
    assert.ok(!(await workCard.innerText()).includes(sample.summary));
    assert.equal(await page.locator('.market-shelf').evaluate(img => img.naturalWidth > 0), true);
    await workCard.locator('.market-title-button').click();
    assert.equal(await page.locator('#market-detail-dialog .extension-description').innerText(), sample.summary);
    await page.unroute(detailURL);
    await page.unroute(worksURL);
    const script = {...sample, module:'script', name:'Ping', summary:'Check the current page.', installCount:3};
    await page.route(worksURL, route => route.fulfill({json:{items:[script]}}));
    await page.route(detailURL, route => route.fulfill({json:script}));
    await page.goto(base+'/custom-market.html?module=script');
    const scriptCard = page.locator('.market-card[data-module="script"]');
    assert.equal(await scriptCard.locator('.market-script-summary').innerText(), script.summary);
    assert.equal(await scriptCard.locator('.market-avatar').getAttribute('data-symbol'), 'pulse');
    assert.equal(await scriptCard.locator('.market-script-footer .market-count').innerText(), '3');
    await scriptCard.locator('.market-title-button').click();
    assert.equal(await page.locator('#market-detail-dialog .extension-description').innerText(), script.summary);
    await page.unroute(detailURL);
    await page.unroute(worksURL);
    const extensions = (await (await page.request.get(base+'/extensions.json')).json()).extensions;
    await page.goto(base+'/extensions.html');
    const storeLinks = await page.locator('.extension-card').evaluateAll(cards => cards.map(card => ({
      id:card.id, install:card.querySelector('[data-install-extension]').href,
      official:card.querySelector('.catalog-button:not(.primary)').getAttribute('href'),
      icon:card.querySelector('.extension-logo').naturalWidth
    })));
    assert.equal(storeLinks.length, extensions.length);
    for (const [index, item] of extensions.entries()) {
      const link = storeLinks[index];
      assert.equal(link.id, item.id);
      assert.ok(link.icon > 0, 'Extension icon: '+item.id);
      assert.equal(link.official, item.url);
      assert.equal(new URL(link.install).searchParams.get('url'), new URL(item.url,'https://soulo.dkluge.com/').href);
    }
    const listing = extensions.find(item => item.id === 'faststream');
    const work = {...sample, module:'webExtension', version:42, sourceURL:listing.url,
      name:listing.name, summary:'Original submission', hasScript:true, installCount:7};
    await page.route(worksURL, route => route.fulfill({json:{items:[work]}}));
    await page.route(detailURL, route => route.fulfill({json:work}));
    await page.goto(base+'/custom-market.html?module=webExtension');
    const extensionCard = page.locator('.market-card[data-work="'+work.id+'"]');
    await extensionCard.locator('.market-tested-version').waitFor();
    for (const entry of extensions.filter(item => item.showInMarket)) {
      const localCard = page.locator('.market-card .market-title-button[href="extensions.html#'+entry.id+'"]');
      assert.equal(await localCard.count(), 1, entry.id);
    }
    assert.equal(await extensionCard.locator('.market-extension-summary').innerText(), listing.description_en);
    assert.equal(await extensionCard.locator('.market-tested-version').innerText(), 'v'+listing.version);
    assert.equal(await extensionCard.locator('.market-install').getAttribute('href'),
      'soulo://custom-market/work/'+work.id+'?version=42');
    await extensionCard.locator('.market-scan').click();
    assert.ok(await page.locator('#market-qr-dialog canvas').isVisible());
    await page.keyboard.press('Escape');
    await extensionCard.locator('.market-title-button').click();
    const extensionDetail = page.locator('#market-detail-dialog');
    assert.equal(await extensionDetail.locator('.market-compatibility-note').innerText(), listing.note_en);
    assert.ok((await extensionDetail.locator('.market-meta-list').innerText()).includes('v42'));
    await page.unroute(detailURL);
    await page.unroute(worksURL);
    const manager = extensions.find(entry => entry.id === 'tampermonkey');
    const chromeSource = manager.marketSources.find(entry => entry.store === 'chrome');
    const original = {...work, sourceURL:chromeSource.url, name:manager.name};
    await page.route(worksURL, route => route.fulfill({json:{items:[original]}}));
    await page.route(detailURL, route => route.fulfill({json:original}));
    await page.goto(base+'/custom-market.html?module=webExtension');
    const alternate = extensionCard.locator('.market-alt-store');
    await alternate.waitFor();
    assert.equal(await extensionCard.locator('.market-store').innerText(), 'Chrome');
    assert.equal(await extensionCard.locator('.market-install').getAttribute('href'),
      'soulo://custom-market/work/'+original.id+'?version=42');
    await extensionCard.locator('.market-title-button').click();
    assert.ok((await extensionDetail.locator('.market-detail-info .market-inline-note').first().innerText()).includes(chromeSource.souloVersion));
    await page.keyboard.press('Escape');
    await alternate.click();
    await page.waitForURL('**/extensions.html#tampermonkey');
    const edgeLink = await page.locator('#tampermonkey [data-install-extension]').getAttribute('href');
    assert.equal(new URL(edgeLink).searchParams.get('url'), manager.url);
    assert.equal(new URL(manager.url).hostname, 'microsoftedge.microsoft.com');
    await page.unroute(detailURL);
    await page.unroute(worksURL);
    await page.route(worksURL, route => route.fulfill({json:{items:[], visibleModules:[]}}));
    const catalogLoaded = page.waitForResponse(response => response.url().endsWith('/extensions.json'));
    await page.goto(base+'/custom-market.html?module=webExtension&q=NextPage');
    await (await catalogLoaded).finished();
    await page.locator('#market-list[aria-busy="false"]').waitFor({state:'attached'});
    assert.equal(await page.locator('.market-card').count(), 0);
    await page.unroute(worksURL);

    let release;
    const held = new Promise(resolve => { release = resolve; });
    await page.route('**/extensions.json', async route => { await held; await route.continue(); });
    await page.goto(base+'/custom-market.html?module=webExtension&q=NextPage', {waitUntil:'domcontentloaded'});
    await page.locator('#market-list[aria-busy="false"]').waitFor({state:'attached', timeout:4000});
    release();

    const nextPage = page.locator('.market-card').filter({hasText:'NextPage'});
    await nextPage.locator('.market-install').click();
    await page.waitForURL('**/extensions.html#nextpage');
    await page.locator('#nextpage summary').click();
    assert.ok(await page.locator('#nextpage .extension-tested').isVisible());
    assert.ok(await page.locator('#nextpage .extension-note').isVisible());
    const store = await page.locator('#nextpage a[target="_blank"]').getAttribute('href');
    assert.ok(store.endsWith('/iokagnmembcjfocpbfmdojdghbfjpmkb'));
    const install = await page.locator('#nextpage a[data-install-extension]').getAttribute('href');
    assert.equal(new URL(install).searchParams.get('url'), store);
    await page.goto(base+'/extensions.html');
    const addon = page.locator('#search-platform-capture');
    assert.equal(await addon.locator('h2').innerText(), 'Soulo Search Platform');
    const download = await addon.locator('a[download]').getAttribute('href');
    const archive = await page.request.get(base+'/'+download);
    assert.ok(archive.ok());
    assert.equal((await archive.body()).subarray(0, 4).toString('hex'), '504b0304');
    await page.goto(base+'/');
    await page.locator('.nav-links a[href^="custom-market.html?v="]').click();
    await page.waitForURL(url => url.pathname.endsWith('/custom-market.html') && url.searchParams.has('v'));
    const marketHref = await page.locator('.nav-links a[aria-current="page"]').getAttribute('href');
    assert.equal(new URL(marketHref, base).href, page.url());
    await directoryLink.click();
    await page.waitForURL('**/directory.html');
    await page.goto(base+'/');
    await page.locator('.sources-link a').click();
    await page.waitForURL(url => url.pathname.endsWith('/custom-market.html') && url.searchParams.get('module') === 'platform' && url.searchParams.has('v'));
    await page.locator('.market-source-card').first().waitFor();
    assert.equal(await page.locator('.market-source-card').count(), sourceCount);

    for (const width of [320, 360, 390, 768, 1024, 1081, 1280]) {
      await page.setViewportSize({width, height: 900});
      let homeNavigation;
      for (const file of ['', 'custom-market.html', 'market-publish.html', 'market-submissions.html', 'directory.html', 'movies.html', 'resources.html', 'stocks.html', 'reading.html', 'music.html', 'sources.html', 'privacy.html', 'extensions.html']) {
        await page.goto(base+'/'+file);
        await page.evaluate(async () => { await document.fonts.ready; });
        const dimensions = await page.evaluate(() => ({viewport:innerWidth, content:document.documentElement.scrollWidth}));
        assert.ok(dimensions.content <= dimensions.viewport, `${file || 'index.html'} overflows at ${width}px: ${dimensions.content}`);
        const navigation = await page.locator('[data-shared-nav]').evaluate(header => {
          const box = selector => {
            const element = header.querySelector(selector);
            const rect = element.getBoundingClientRect();
            const style = getComputedStyle(element);
            return {x:rect.x, y:rect.y, width:rect.width, height:rect.height, font:style.fontSize, weight:style.fontWeight};
          };
          return {nav:box('.nav'), brand:box('.brand'), links:box('.nav-links'), tools:box('.nav-tools')};
        });
        if (!file) homeNavigation = navigation;
        else assert.deepEqual(navigation, homeNavigation, `Navigation differs on ${file} at ${width}px`);
        assert.deepEqual(await page.locator('[data-shared-nav] .nav-links a').evaluateAll(links => links.map(a => a.getAttribute('href'))),
          [marketHref, 'directory.html']);
        const legacyLinks = await page.locator('a[href]:not([href^="#"])').evaluateAll(links => links.filter(a =>
          a.origin === location.origin && /^\/(movies|reading|music|resources|stocks|magnets|pans)\.html$/.test(a.pathname)
        ).map(a => a.href));
        assert.deepEqual(legacyLinks, [], file);
        assert.ok(await directoryLink.isVisible());
        assert.equal(await directoryLink.innerText(), 'Directory', file+' at '+width);
        assert.equal(await page.locator('#language-toggle').innerText(), '中文');
        assert.equal(await page.locator('.nav-links a > svg:first-child').count(), 2);
        if (file === 'directory.html') {
          const iconWidth = await page.locator('.directory-icon').first().evaluate(icon => icon.getBoundingClientRect().width);
          assert.equal(iconWidth, width <= 360 ? 22 : width <= 690 ? 26 : 32);
          assert.equal(await page.locator('.site-title small').first().isVisible(), width > 690);
          const glow = await page.locator('.directory-icon.has-icon').first().evaluate(icon => {
            const style = getComputedStyle(icon, '::before');
            return style.backgroundImage !== 'none' && style.filter.includes('blur(') &&
              Number(style.opacity) > 0 && getComputedStyle(icon.closest('a')).overflow === 'hidden';
          });
          assert.ok(glow, `Missing or unclipped directory icon background at ${width}px`);
          const clipped = await page.locator('.site-title').evaluateAll(labels => labels
            .filter(label => label.scrollHeight > label.clientHeight + 1 || label.scrollWidth > label.clientWidth + 1)
            .map(label => label.innerText));
          assert.deepEqual(clipped, [], `Clipped directory labels at ${width}px`);
          const columns = await page.locator('.site-group ul').first().evaluate(list => getComputedStyle(list).gridTemplateColumns.split(' ').length);
          assert.equal(columns, width > 1100 ? 4 : 3);
          const firstHeight = await page.locator('.site-group li a').first().evaluate(link => link.getBoundingClientRect().height);
          const [minHeight, maxHeight] = width > 690 ? [60, 70] : [44, 50];
          assert.ok(firstHeight >= minHeight && firstHeight <= maxHeight, `Directory row height at ${width}px: ${firstHeight}`);
          assert.equal(await page.locator('.site-group a > svg').first().isVisible(), width > 690);
          assert.ok(await page.locator('.directory-index [data-filter="resources"]').isVisible());
        }
        if (await page.locator('.site-footer').count()) {
          assert.equal(await page.locator('.footer-links a[href^="custom-market.html?v="]').count(), 1);
          assert.equal(await page.locator('.footer-links a[href="directory.html"]').innerText(), 'Directory');
          const tools = page.locator('.footer-links a[href="https://www.dkluge.com/zh/bag"]');
          assert.equal(await tools.getAttribute('target'), '_blank');
          assert.match(await tools.getAttribute('rel'), /noopener/);
          for (const [site, name] of [['weishu', 'WeiShu Notes'], ['litiva', 'Litiva']]) {
            const link = page.locator(`.footer-links a[href="https://${site}.dkluge.com/"]`);
            assert.equal(await link.innerText(), name, file);
            assert.equal(await link.getAttribute('target'), '_blank');
            assert.equal(await link.getAttribute('rel'), 'noopener noreferrer');
          }
        }
        assert.ok(await page.locator('.nav-links a[href^="custom-market.html?v="]').isVisible());
        assert.equal(await page.locator('[data-shared-nav] summary').count(), 0);
      }
    }
    const nojs = await browser.newContext({javaScriptEnabled: false, viewport: {width: 1280, height: 900}});
    const plain = await nojs.newPage();
    await plain.goto(base+'/directory.html');
    assert.equal(await plain.locator('.site-group a:visible').count(), destinations.size);
    assert.equal(await plain.locator('#directory-search').isVisible(), false);
    await plain.goto(base+'/movies.html');
    assert.equal(await plain.locator('.movie-card:visible').count(), total);
    assert.equal(await plain.locator('.movie-category:visible').count(), movieData.categories.length);
    assert.equal(await plain.locator('.favorite-button:visible').count(), 0);
    await plain.goto(base+'/pans.html');
    await plain.waitForURL('**/directory.html#resources');
    assert.ok(await plain.locator('#resources').isVisible());
    await plain.goto(base+'/resources.html#cloud-engine');
    assert.equal(await plain.locator('.movie-card:visible').count(), resourceTotal);
    assert.equal(await plain.locator('.movie-category:visible').count(), magnetData.categories.length + panData.categories.length);
    assert.equal(await plain.locator('.favorite-button:visible').count(), 0);
    await plain.goto(base+'/stocks.html');
    assert.equal(await plain.locator('.movie-card:visible').count(), stockData.sites.length);
    assert.equal(await plain.locator('.favorite-button:visible').count(), 0);
    await plain.goto(base+'/sources.html');
    assert.equal(await plain.locator('.source-card:visible').count(), sourceCount);
    assert.equal(await plain.locator('.source-copy:visible').count(), 0);
    for (const [kind, data] of [['reading', readingData], ['music', musicData]]) {
      await plain.setViewportSize({width: 390, height: 844});
      await plain.goto(base+'/'+kind+'.html');
      assert.equal(await plain.locator('.movie-card:visible').count(), data.sites.length);
      assert.equal(await plain.locator('.nav-links a:visible').count(), 2);
      assert.equal(await plain.locator('.nav-menu-toggle').isVisible(), false);
    }
    const unavailableClipboard = await browser.newContext();
    await unavailableClipboard.route('https://hm.baidu.com/**', route => route.abort());
    await unavailableClipboard.addInitScript(() => {
      Object.defineProperty(navigator, 'clipboard', {value: {writeText:async () => {throw new Error('Blocked');}}});
      document.execCommand = () => false;
    });
    const fallback = await unavailableClipboard.newPage();
    fallback.on('pageerror', error => errors.push(error.message));
    await fallback.goto(base+'/sources.html');
    await fallback.locator('#filterInput').fill('GitHub');
    await fallback.locator('#copyVisibleButton').click();
    assert.ok(await fallback.locator('#jsonPanel').evaluate(element => element.open));
    assert.equal(JSON.parse(await fallback.locator('#jsonPreview').innerText())[0].name, 'GitHub');
    // Corrupt or unavailable local storage must not prevent browsing.
    const restricted = await browser.newContext();
    await restricted.route('https://hm.baidu.com/**', route => route.abort());
    await restricted.addInitScript(() => {
      Storage.prototype.getItem = () => { throw new DOMException('Blocked', 'SecurityError'); };
      Storage.prototype.setItem = () => { throw new DOMException('Blocked', 'SecurityError'); };
    });
    const privatePage = await restricted.newPage();
    privatePage.on('pageerror', error => errors.push(error.message));
    await privatePage.goto(base+'/movies.html');
    await privatePage.locator('[data-favorite="pbkan"]').click();
    assert.match(await privatePage.locator('#movie-toast').innerText(), /仅在本页有效/);
    await privatePage.locator('#show-favorites').click();
    assert.equal(await privatePage.locator('.movie-card:visible').count(), 1);
    assert.deepEqual(errors, []);
    console.log(`PASS: merged resources and legacy favorites, stock navigation, ${readingData.sites.length} reading and ${musicData.sites.length} music entries; bilingual search, isolated favorites, icons, tools link, directory filters and identical navigation at 7 widths, clipboard, no-JS, and blocked storage.`);
  } finally {
    await browser.close();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
