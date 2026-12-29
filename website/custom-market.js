(() => {
  'use strict';
  const PRODUCTION_API = 'https://api2.dkluge.com/api/soulo/custom-market/v1';
  const APP_STORE = 'https://apps.apple.com/app/id6761165330';
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
  const BLOCKED_KEY = 'soulo-market-blocked-authors';

  const list = document.getElementById('market-list');
  const platformDirectory = document.getElementById('market-platform-directory');
  const status = document.getElementById('market-status');
  const more = document.getElementById('market-more');
  const search = document.getElementById('market-search');
  const sortEl = document.getElementById('market-sort');
  const categoriesEl = document.getElementById('market-categories');
  const blockedBar = document.getElementById('market-blocked-bar');
  const dialog = document.getElementById('market-detail-dialog');
  const zoomDialog = document.getElementById('market-zoom-dialog');
  const qrDialog = document.getElementById('market-qr-dialog');
  const dialogBody = document.getElementById('market-dialog-body');
  if (!list || !status || !more || !search || !categoriesEl) return;

  // Local API override is honoured ONLY when served from localhost/127.0.0.1.
  const local = ['localhost', '127.0.0.1'].includes(location.hostname);
  const queryParams = new URLSearchParams(location.search);
  const override = local ? queryParams.get('api') : null;
  const API = override && /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?\/api\/soulo\/custom-market\/v1$/.test(override) ? override : PRODUCTION_API;

  const MODULE_ORDER = ['home', 'newTab', 'widget', 'platform', 'script', 'webExtension'];
  const MODULE_NAMES = {
    home: ['首页', 'Home'],
    newTab: ['新标签页', 'New Tab'],
    widget: ['小组件', 'Widget'],
    platform: ['搜索平台', 'Search Platform'],
    script: ['用户脚本', 'User Script'],
    webExtension: ['浏览器扩展', 'Extension']
  };
  const REPORT_CATEGORIES = [
    ['malicious', '恶意代码或安全风险', 'Malicious code or security risk'],
    ['inappropriate', '不当或违规内容', 'Inappropriate content'],
    ['copyright', '侵权或冒用', 'Copyright or impersonation'],
    ['broken', '无法使用或失效', 'Broken or non-functional'],
    ['spam', '垃圾广告', 'Spam'],
    ['other', '其他问题', 'Other']
  ];

  const words = {
    loading: ['正在加载…', 'Loading…'],
    empty: ['还没有上架的作品。', 'No works have been listed yet.'],
    noMatch: ['没有找到匹配的作品。', 'No matching works found.'],
    error: ['暂时无法加载市场，请稍后重试。', 'The market could not be loaded. Please try again later.'],
    retry: ['重试', 'Retry'],
    installShort: ['安装', 'Install'],
    zoom: ['查看大图', 'Enlarge preview'],
    install: ['在 Soulo 中安装', 'Install in Soulo'],
    detail: ['详情', 'Details'],
    getApp: ['获取 / 更新 Soulo', 'Get / Update Soulo'],
    by: ['作者：', 'By '],
    needs: ['需要 Soulo ', 'Requires Soulo '],
    scan: ['扫码安装', 'Scan to install'],
    scanShort: ['扫码', 'Scan'],
    scanHint: ['打开 Soulo 的扫码功能，扫描后即可预览并安装。', 'Scan this code in Soulo to preview and install.'],
    copyPrompt: ['复制 AI 提示词', 'Copy AI Prompt'],
    manualCopy: ['请选择并复制以下内容', 'Select and copy the text below'],
    applyPlatform: ['添加到 Soulo', 'Add to Soulo'],
    scanCode: ['作品安装二维码', 'Work installation QR code'],
    sourceLink: ['查看安装来源', 'View original source'],
    directory: ['搜索源目录', 'Search Directory'],
    directoryCount: ['{n} 个搜索平台', '{n} search platforms'],
    categoryUse: ['搜索用途', 'Search use'],
    anyUse: ['不限', 'Any'],
    trialSearch: ['试搜', 'Try'],
    copyConfig: ['复制配置', 'Copy setup'],
    copyResults: ['复制当前结果', 'Copy results'],
    copied: ['配置已复制', 'Setup copied'],
    store: ['官方商店', 'Official store'],
    archive: ['原始下载', 'Original download'],
    marketPlatforms: ['市场投稿', 'Market submissions'],
    testedOn: ['验证版本', 'Tested on'],
    storePermissions: ['安装时，Soulo 会显示扩展实际申请的权限。', 'Soulo shows the permissions requested by the downloaded extension before installation.'],
    ratingEveryone: ['全年龄', 'Everyone'],
    ratingTeen: ['12+ 进阶', '12+ Teen'],
    permissionsTitle: ['适用权限与访问网站范围', 'Permissions & Website Access'],
    noExtraPerms: ['无额外敏感权限或网站访问声明。', 'No extra permissions or website access declared.'],
    permsLabel: ['声明权限', 'Permissions'],
    sitesLabel: ['访问网站范围', 'Website Scope'],
    scriptWarn: ['此作品包含可执行脚本，安装前请确认来源与权限。', 'This work includes executable script code. Review its permissions before installing.'],
    scriptBadge: ['含脚本', 'Includes script'],
    integrity: ['完整性校验 (SHA-256)', 'Integrity (SHA-256)'],
    size: ['包体积', 'Package size'],
    version: ['版本', 'Version'],
    module: ['分类', 'Category'],
    rating: ['内容分级', 'Content Rating'],
    author: ['作者', 'Author'],
    reportOpen: ['举报此作品', 'Report Work'],
    reportSubmit: ['提交举报', 'Submit Report'],
    reportDetailPlaceholder: ['请说明具体问题（至少 5 个字）', 'Describe the issue (at least 5 characters)'],
    reportContactPlaceholder: ['联系方式（选填）', 'Contact info (optional)'],
    reportSent: ['举报已提交，感谢反馈。', 'Report submitted. Thank you.'],
    reportFail: ['提交失败，请检查内容后重试。', 'Failed to submit report. Please check your input.'],
    blockAuthor: ['屏蔽该作者', 'Block Author'],
    unblockAuthor: ['取消屏蔽该作者', 'Unblock Author'],
    blockedBanner: ['已在本浏览器隐藏 {n} 位已屏蔽作者的作品。', 'Hiding works from {n} blocked author(s) in this browser.'],
    clearBlocked: ['清空屏蔽', 'Clear blocked'],
    unavailable: ['该作品已下架、被隐藏或不存在。', 'This work is unavailable or has been unlisted.'],
    revoked: ['该作品版本已被管理员停用，无法安装。', 'This work version has been disabled and cannot be installed.'],
    close: ['关闭', 'Close'],
    sortNewest: ['最新上架', 'Newest'],
    sortUpdated: ['最近更新', 'Updated'],
    sortName: ['名称', 'Name']
  };
  const zh = () => !document.documentElement.lang.startsWith('en');
  const say = key => words[key][zh() ? 0 : 1];
  const modName = mod => (MODULE_NAMES[mod] || [mod, mod])[zh() ? 0 : 1];

  function loadBlocked() {
    try {
      const raw = JSON.parse(localStorage.getItem(BLOCKED_KEY) || '[]');
      return Array.isArray(raw) ? raw.filter(x => typeof x === 'string') : [];
    } catch { return []; }
  }
  function saveBlocked(values) {
    try { localStorage.setItem(BLOCKED_KEY, JSON.stringify([...new Set(values)])); } catch {}
  }

  const state = {
    module: 'home',
    sort: 'newest',
    visibleModules: ['home', 'newTab', 'widget', 'platform', 'script', 'webExtension'],
    items: [],
    cursor: null,
    query: '',
    request: 0,
    phase: 'loading',
    blocked: loadBlocked(),
    activeDetail: null
  };

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  // The catalog can return a relative preview path or its absolute API URL.
  // Bind the image to this exact work and version before creating a request.
  function resolvePreviewURL(item) {
    if (typeof item.previewImageUrl !== 'string' || !installLink(item)) return null;
    try {
      const url = new URL(item.previewImageUrl, API + '/');
      const expected = API + '/works/' + item.id + '/versions/' + item.version + '/preview';
      if (url.origin + url.pathname === expected && !url.username && !url.password &&
          !url.hash && (!url.search || /^\?v=[a-f\d]+$/i.test(url.search))) return url.href;
    } catch {}
    return null;
  }

  function symbol(name) {
    const paths = {
      home:'M3 10 12 3l9 7v9q0 2-2 2h-5v-7h-4v7H5q-2 0-2-2Z',
      newTab:'M5 3h14q2 0 2 2v14q0 2-2 2H5q-2 0-2-2V5q0-2 2-2Zm7 5v8m-4-4h8',
      widget:'M3 4h7v7H3zm11 0h7v7h-7zM3 15h18v6H3z',
      platform:'M17 10.5a6.75 6.75 0 1 1-13.5 0 6.75 6.75 0 0 1 13.5 0ZM15.5 15.5l5.5 5.5',
      script:'M7 7l-5 5 5 5m10-10 5 5-5 5M14 4l-4 16',
      tabs:'M6 7V5a2 2 0 0 1 2-2h11a2 2 0 0 1 2 2v11M5 7h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2Zm3 5 4 4m0-4-4 4',
      pulse:'M2 12h5l3-9 4 18 3-9h5',
      language:'M2 5h13M8 2v3m4 0c-.7 5-3.5 9-9 12m2-9c1.5 3 3.1 5.1 6 7m1 6 5-12 5 12m-8-4h6',
      reader:'M12 6C9 4 5 4 2 4v14c3 0 7 0 10 2 3-2 7-2 10-2V4c-3 0-7 0-10 2Zm0 0v14',
      progress:'M4 4h16v5H4zM8 4v5M4 14h16M4 19h10',
      chevron:'M9 5l7 7-7 7',
      webExtension:'M3 6h6a3 3 0 1 1 6 0h4v5a3 3 0 1 1 0 6v4h-5a3 3 0 1 0-6 0H3z',
      expand:'M9 4H4v5m11-5h5v5M4 15v5h5m11-5v5h-5',
      installs:'M12 3v12m-5-5 5 5 5-5M4 16v3q0 2 2 2h12q2 0 2-2v-3'
    };
    const svg = document.createElementNS('http://www.w3.org/2000/svg','svg');
    svg.setAttribute('viewBox','0 0 24 24');
    svg.setAttribute('aria-hidden','true');
    svg.setAttribute('class','market-icon');
    const path = document.createElementNS(svg.namespaceURI,'path');
    path.setAttribute('d',paths[name] || paths.home);
    svg.append(path);
    return svg;
  }

  function httpsSource(raw) {
    try {
      const url = new URL(raw);
      if (url.protocol === 'https:' && !url.username && !url.password) return url.href;
    } catch {}
    return null;
  }

  function installLink(item) {
    if (!UUID.test(item.id) || !Number.isSafeInteger(item.version) || item.version < 1) return null;
    // Always build the deep link from the verified ID and version.
    return `soulo://custom-market/work/${item.id.toLowerCase()}?version=${item.version}`;
  }

  function scanButton(item) {
    const btn = el('button', 'catalog-button market-scan');
    btn.type = 'button';
    btn.title = say('scan');
    btn.setAttribute('aria-label', say('scan'));
    const icon = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    icon.setAttribute('viewBox', '0 0 24 24');
    icon.setAttribute('aria-hidden', 'true');
    const path = document.createElementNS(icon.namespaceURI, 'path');
    path.setAttribute('fill-rule', 'evenodd');
    path.setAttribute('d', 'M2 2h8v8H2zm2 2v4h4V4zm10-2h8v8h-8zm2 2v4h4V4zM2 14h8v8H2zm2 2v4h4v-4zm10-2h3v3h-3zm5 0h3v3h-3zm-5 5h3v3h-3zm5 0h3v3h-3z');
    icon.append(path);
    btn.append(icon, el('span', '', say('scanShort')));
    btn.addEventListener('click', () => showInstallCode(item));
    return btn;
  }

  function showInstallCode(item) {
    if (!installLink(item)) return;
    const url = new URL(`/custom-market/work/${item.id.toLowerCase()}`, 'https://soulo.dkluge.com');
    const card = el('div', 'market-dialog-card');
    const header = el('div', 'market-dialog-head');
    const title = el('h2', '', say('scan'));
    title.id = 'market-qr-title';
    const close = el('button', 'market-dialog-close', '×');
    close.type = 'button';
    close.setAttribute('aria-label', say('close'));
    close.addEventListener('click', () => qrDialog.close());
    header.append(title, close);
    card.append(header);

    if (typeof window.qrcode === 'function') {
      const qr = window.qrcode(0, 'M');
      qr.addData(url.href);
      qr.make();
      const canvas = el('canvas', 'market-qr-code');
      const count = qr.getModuleCount();
      const scale = 8;
      canvas.width = canvas.height = (count + 8) * scale;
      canvas.setAttribute('role', 'img');
      canvas.setAttribute('aria-label', say('scanCode'));
      const context = canvas.getContext('2d');
      context.fillStyle = '#fff';
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.fillStyle = '#141321';
      for (let row = 0; row < count; row++) {
        for (let col = 0; col < count; col++) {
          if (qr.isDark(row, col)) context.fillRect((col + 4) * scale, (row + 4) * scale, scale, scale);
        }
      }
      card.append(canvas, el('p', 'market-inline-note', say('scanHint')));
    }

    const link = el('a', 'market-qr-link', item.name);
    link.href = url.href;
    card.append(link);
    qrDialog.replaceChildren(card);
    qrDialog.showModal();
  }

  function formatBytes(n) {
    if (!Number.isFinite(n) || n <= 0) return '—';
    return n < 1024 ? `${n} B` : `${(n / 1024).toFixed(1)} KB`;
  }

  function renderCategories() {
    const tabs = state.visibleModules;
    if (!tabs.includes(state.module)) state.module = tabs[0] || 'home';
    const focused = categoriesEl.contains(document.activeElement);
    categoriesEl.replaceChildren(...tabs.map(mod => {
      const btn = el('button', 'market-cat', modName(mod));
      btn.type = 'button';
      btn.setAttribute('role','tab');
      btn.tabIndex = state.module === mod ? 0 : -1;
      btn.prepend(symbol(mod));
      btn.dataset.module = mod;
      btn.setAttribute('aria-selected', String(state.module === mod));
      btn.addEventListener('click', () => {
        if (state.module === mod) return;
        state.module = mod;
        sourceCategory = '';
        saveFilters();
        load(false);
      });
      return btn;
    }));
    const active = categoriesEl.querySelector('[aria-selected="true"]');
    if (focused) active?.focus({preventScroll:true});
    if (active && (active.offsetLeft < categoriesEl.scrollLeft ||
        active.offsetLeft + active.offsetWidth > categoriesEl.scrollLeft + categoriesEl.clientWidth)) {
      categoriesEl.scrollLeft = active.offsetLeft - (categoriesEl.clientWidth - active.offsetWidth) / 2;
    }
  }
  categoriesEl.addEventListener('keydown', event => {
    const tabs = [...categoriesEl.querySelectorAll('[role=tab]')];
    const i = tabs.indexOf(event.target);
    if (i < 0) return;
    const next = {ArrowLeft:i - 1, ArrowRight:i + 1, Home:0, End:tabs.length - 1}[event.key];
    if (typeof next === 'number') {
      event.preventDefault();
      tabs[(next + tabs.length) % tabs.length].click();
    }
  });

  function renderBlockedBar() {
    if (!blockedBar) return;
    if (!state.blocked.length) {
      blockedBar.hidden = true;
      blockedBar.replaceChildren();
      return;
    }
    blockedBar.hidden = false;
    const msg = el('span', '', say('blockedBanner').replace('{n}', String(state.blocked.length)));
    const clear = el('button', 'catalog-button', say('clearBlocked'));
    clear.type = 'button';
    clear.addEventListener('click', () => {
      state.blocked = [];
      saveBlocked([]);
      render();
    });
    blockedBar.replaceChildren(msg, clear);
  }

  function badgesFor(item) {
    const wrap = el('div', 'market-badges');
    wrap.append(el('span', 'market-pill', modName(item.module)));
    if (item.hasScript && item.module !== 'script') wrap.append(el('span', 'market-pill', say('scriptBadge')));
    if (item.contentRating === 'teen') wrap.append(el('span', 'market-pill teen', say('ratingTeen')));
    return wrap;
  }

  let officialExtensions;
  const sourceCategoriesEN = {
    ai: 'AI Search', general: 'General Search', academic: 'Academic',
    social: 'Social & Content', developer: 'Developer', shopping: 'Shopping',
    comic: 'Comics & Art', video: 'Video & Streaming', book: 'Books & Reading'
  };
  const requestedCategory = /^#category-([a-z]+)$/.exec(location.hash)?.[1];
  let sourceCategory = requestedCategory || '';
  let sourceCatalog;
  let sourceRequest;

  function openWorkButton(item, className, text) {
    const button = el('button', className, text);
    button.type = 'button';
    button.dataset.openWork = item.id;
    button.addEventListener('click', () => openDetail(item.id, { fromCard: true }));
    return button;
  }

  function workImage(item, fallbackIcon) {
    const url = fallbackIcon || resolvePreviewURL(item);
    if (!url) return null;
    const image = el('img', 'market-preview-img');
    image.referrerPolicy = 'no-referrer';
    image.src = url;
    image.alt = '';
    image.loading = 'lazy';
    image.decoding = 'async';
    return image;
  }

  function workSummary(item, listing) {
    const summary = (zh() ? listing?.description : listing?.description_en)?.trim() || item.summary?.trim();
    if (summary) return summary;
    // Some community works have no description. Show only declared capabilities.
    const permissions = Array.isArray(item.permissions) ? item.permissions : [];
    const labels = [
      ['action:bookmarks', '收藏', 'Bookmarks'], ['action:history', '历史记录', 'History'],
      ['action:downloads', '下载', 'Downloads'], ['action:files', '文件', 'Files'],
      ['action:wallpaper', '壁纸', 'Wallpaper'], ['action:tabs', '标签页', 'Tabs']
    ];
    const actions = labels.filter(([key]) => permissions.includes(key)).map(label => label[zh() ? 1 : 2]);
    if (actions.length) return actions.slice(0, 3).join(' · ');
    if (permissions.includes('wallpaper')) return zh() ? '使用当前壁纸' : 'Uses your current wallpaper';
    return '';
  }

  function storeName(url) {
    if (!url) return '';
    const host = new URL(url).hostname;
    return {
      'chromewebstore.google.com': 'Chrome', 'chrome.google.com': 'Chrome',
      'microsoftedge.microsoft.com': 'Edge', 'addons.mozilla.org': 'Firefox',
      'www.addons.mozilla.org': 'Firefox', 'soulo.dkluge.com': 'Soulo'
    }[host] || host;
  }

  // These short review notes only apply to the exact packages we inspected.
  // New versions and other submissions use the author's own summary.
  const scriptNotes = new Map([
    ['b2af05d1462c5ced97970fc6b2d894fa23a587b9daa8d7c9f1873a1e92f6ecf8',
      ['此版本在 Soulo 中仅能关闭当前标签页。', 'This version can only close the current tab in Soulo.']],
    ['8987e686ffc1a306fe99c4930cbd6687fa87b9903cc51ec5febceff33a207928',
      ['查看当前网页的 HTTP 状态、耗时和响应大小。', 'Check the current page’s HTTP status, response time and size.']],
    ['ed62f656a7357c9a7176d7119e16c6025d69fe72b7840cc501c21c665c5c89db',
      ['通过外部服务翻译网页，可切换语言和恢复原文。', 'Translate page text with external services, switch languages or restore the original.']]
  ]);

  function scriptSymbol(name) {
    if (/标签页|\btabs?\b/i.test(name)) return 'tabs';
    if (/测速|延迟|\bping\b/i.test(name)) return 'pulse';
    if (/翻译|translat/i.test(name)) return 'language';
    if (/进度|progress/i.test(name)) return 'progress';
    if (/阅读|reader/i.test(name)) return 'reader';
    return 'script';
  }

  function preview(item, fallbackIcon, compact = false) {
    const frame = openWorkButton(item, compact ? 'market-avatar' : 'market-preview-wrap');
    frame.setAttribute('aria-label', say('detail') + ' · ' + item.name);
    const fallback = el('span', 'market-art-fallback');
    const glyph = item.module === 'script' ? scriptSymbol(item.name) : item.module;
    frame.dataset.symbol = glyph;
    fallback.append(symbol(glyph));
    frame.append(fallback);
    const cover = workImage(item, fallbackIcon);
    if (cover) {
      const reveal = () => {
        if (!cover.naturalWidth) return;
        fallback.remove();
        frame.classList.add('is-loaded');
        if (!compact) {
          // A single, already cached screenshot also supplies the soft backdrop.
          frame.style.setProperty('--cover', 'url("' + cover.src + '")');
        }
      };
      cover.addEventListener('load', reveal, {once:true});
      cover.addEventListener('error', () => cover.remove(), {once:true});
      frame.append(cover);
      if (cover.complete) reveal();
    }
    if (!compact) {
      const expand = el('span', 'market-expand');
      expand.append(symbol('expand'));
      frame.append(expand);
    }
    return frame;
  }

  function finishCompactCard(article, body, facts, actions, note, kind) {
    const trigger = body.querySelector('.market-title-button');
    trigger.append(symbol('chevron'));
    trigger.setAttribute('aria-label', say('detail') + ' · ' + trigger.textContent);
    article.append(body);
    if (note) article.append(el('p', 'market-' + kind + '-summary', note));
    const footer = el('div', 'market-' + kind + '-footer');
    footer.append(facts, actions);
    article.append(footer);
  }

  function extensionSource(facts, source, listing) {
    if (source) {
      const store = el('span','market-store',storeName(source));
      store.title = listing?.storeName || new URL(source).hostname;
      facts.append(store);
    }
    if (listing?.version) {
      const version = el('span','market-tested-version','v' + listing.version);
      version.title = say('testedOn') + ' · Soulo ' + (listing.souloVersion || officialExtensions.minVersion);
      version.setAttribute('aria-label', version.title + ' · ' + version.textContent);
      facts.append(version);
    }
  }

  function preferredStoreLink(listing) {
    const store = storeName(listing.preferredURL);
    const link = el('a','market-alt-store',zh() ? store + ' 版' : store + ' version');
    link.href = 'extensions.html#' + encodeURIComponent(listing.id);
    link.setAttribute('aria-label', listing.name + ' · ' + link.textContent);
    return link;
  }

  function card(item) {
    const article = el('article', 'market-card');
    article.dataset.work = item.id;
    article.dataset.module = item.module;
    const compact = ['webExtension','script','platform'].includes(item.module);
    const source = httpsSource(item.sourceURL);
    const official = item.module === 'webExtension' && source ? officialExtensions?.byURL.get(source) : null;
    const body = el('div', 'market-card-body');
    const heading = el('div', 'market-identity-text');
    const title = el('h2');
    const name = (zh() ? official?.name : official?.name_en || official?.name) || item.name;
    title.append(openWorkButton(item, 'market-title-button', name));
    const subtitle = el('p','market-byline',item.authorName);
    subtitle.title = item.authorName;
    if (official?.preferredURL) subtitle.append(' · ', preferredStoreLink(official));
    heading.append(title, subtitle);
    const art = preview(item, official?.icon, compact);
    if (compact) {
      article.classList.add('market-compact');
      body.append(art);
    } else article.append(art);
    body.append(heading);

    const actions = el('div','market-actions');
    const link = installLink(item);
    if (link) {
      const install = el('a', 'market-install', say('installShort'));
      install.setAttribute('aria-label', say('install') + ' · ' + item.name);
      install.href = link;
      install.dataset.installWork = item.id;
      actions.append(install, scanButton(item));
    }
    const facts = el('div','market-card-facts');
    const extension = item.module === 'webExtension';
    if (extension) extensionSource(facts, source, official);
    if (Number.isSafeInteger(item.installCount)) {
      const count = el('span', 'market-count', new Intl.NumberFormat(zh() ? 'zh-CN' : 'en').format(item.installCount));
      count.prepend(symbol('installs'));
      count.title = zh() ? item.installCount + ' 次安装' : item.installCount + (item.installCount === 1 ? ' install' : ' installs');
      count.setAttribute('aria-label', count.title);
      facts.append(count);
    }
    if (!extension) facts.append(el('span', '', 'v' + item.version));
    if (!extension && item.hasScript && item.module !== 'script') facts.append(el('span','market-pill',say('scriptBadge')));
    if (item.contentRating === 'teen') facts.append(el('span','market-pill teen',say('ratingTeen')));
    if (source && !extension) facts.append(el('span','market-store',storeName(source)));
    if (item.module === 'script') {
      const note = scriptNotes.get(item.packageSha256)?.[zh() ? 0 : 1] || workSummary(item);
      finishCompactCard(article, body, facts, actions, note, 'script');
    } else if (extension) {
      finishCompactCard(article, body, facts, actions, workSummary(item, official), 'extension');
    } else if (compact) {
      article.append(body);
      article.append(facts);
      actions.prepend(openWorkButton(item,'market-more-info',say('detail')));
      article.append(actions);
    } else {
      body.append(actions);
      article.append(body,facts);
    }
    return article;
  }

  // Reviewed store links can be listed before there is a versioned market work.
  // Route them through the static details page, never invent a market ID.
  function catalogCards() {
    if (state.module !== 'webExtension' || !state.visibleModules.includes('webExtension') ||
        !officialExtensions || state.phase !== 'ready') return [];
    const terms = state.query.toLowerCase().split(/\s+/).filter(Boolean);
    const cards = [];
    for (const [url, entry] of officialExtensions.byURL) {
      if (!entry.showInMarket || state.items.some(item => item.sourceURL === url)) continue;
      const keywords = [entry.name, entry.name_en, entry.subtitle, entry.subtitle_en, entry.description, entry.description_en].join(' ').toLowerCase();
      if (!terms.every(term => keywords.includes(term))) continue;
      const article = el('article', 'market-card market-compact');
      article.dataset.module = 'webExtension';
      const body = el('div', 'market-card-body');
      const avatar = el('a', 'market-avatar is-loaded');
      const icon = el('img');
      icon.src = entry.icon;
      icon.alt = '';
      avatar.append(icon);
      const heading = el('div', 'market-identity-text');
      const name = zh() ? entry.name : entry.name_en || entry.name;
      const title = el('h2');
      const link = el('a', 'market-title-button', name);
      link.href = 'extensions.html#' + encodeURIComponent(entry.id);
      avatar.href = link.href;
      avatar.setAttribute('aria-label', say('detail') + ' · ' + name);
      title.append(link);
      heading.append(title, el('p', 'market-byline', zh() ? entry.subtitle : entry.subtitle_en));
      body.append(avatar, heading);
      const actions = el('div', 'market-actions');
      const details = el('a', 'market-install', zh() ? '查看并安装' : 'View and install');
      details.href = link.href;
      details.setAttribute('aria-label', details.textContent + ' · ' + name);
      actions.append(details);
      const facts = el('div', 'market-card-facts');
      extensionSource(facts, url, entry);
      if (entry.souloVersion) {
        const build = entry.souloVersion === '1.2.40' ? (zh() ? ' 开发版' : ' dev') : '';
        facts.append(el('span', 'market-tested-app', 'Soulo ' + entry.souloVersion + build));
      }
      finishCompactCard(article, body, facts, actions, workSummary(entry, entry), 'extension');
      cards.push(article);
    }
    return cards;
  }

  let officialRequest;
  async function loadOfficialExtensions() {
    if (officialExtensions) return officialExtensions;
    if (officialRequest) return officialRequest;
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 8000);
    officialRequest = fetch('extensions.json', {credentials:'omit', signal:controller.signal})
      .then(response => {
        if (!response.ok) throw new Error('Extension catalog unavailable');
        return response.json();
      })
      .then(catalog => {
        const byURL = new Map(catalog.extensions.map(item => [new URL(item.url, 'https://soulo.dkluge.com/').href, item]));
        // A published work and its QR code must keep their original install source.
        for (const entry of catalog.extensions) {
          for (const source of entry.marketSources || []) {
            if (!byURL.has(source.url)) byURL.set(source.url, {
              ...entry, ...source, preferredURL:entry.url, showInMarket:false
            });
          }
        }
        return officialExtensions = {byURL, minVersion:catalog.souloVersion};
      })
      .finally(() => { clearTimeout(timeout); officialRequest = null; });
    return officialRequest;
  }

  function safeSearchSource(item) {
    const url = typeof item?.url === 'string' ? item.url : '';
    return typeof item?.name === 'string' && url.split('%@').length === 2 && httpsSource(url.replace('%@', 'Soulo'));
  }

  async function loadSourceCatalog() {
    const response = await fetch('sources.json', {credentials:'omit'});
    if (!response.ok) throw new Error('Directory unavailable');
    const data = await response.json();
    if (!Array.isArray(data.sources) || !Array.isArray(data.categories)) throw new Error('Malformed directory');
    sourceCatalog = {categories:data.categories, sources:data.sources.filter(safeSearchSource)};
  }

  const sourceIcons = JSON.parse(document.getElementById('market-platform-icons')?.textContent || '{}');
  const copyTimers = new WeakMap();

  async function copyText(value, button) {
    let copied = false;
    try {
      await navigator.clipboard.writeText(value);
      copied = true;
    } catch {
      const field = el('textarea', 'market-copy-buffer');
      const parent = button.closest('dialog') || document.body;
      field.readOnly = true;
      field.value = value;
      parent.append(field);
      field.select();
      try { copied = document.execCommand('copy'); } catch {}
      field.remove();
      button.focus({preventScroll:true});
    }
    if (copied) {
      const label = button.dataset.copyLabel || button.textContent;
      button.dataset.copyLabel = label;
      button.textContent = say('copied');
      clearTimeout(copyTimers.get(button));
      copyTimers.set(button, setTimeout(() => { button.textContent = label; }, 1800));
      return;
    }
    const sheet = el('dialog', 'market-dialog');
    const panel = el('div', 'market-dialog-card');
    const header = el('div', 'market-dialog-head');
    const title = el('h2', '', say('manualCopy'));
    const close = el('button', 'market-dialog-close', '×');
    close.type = 'button';
    close.setAttribute('aria-label', say('close'));
    close.addEventListener('click', () => sheet.close());
    header.append(title, close);
    const field = el('textarea', 'market-copy-field');
    field.readOnly = true;
    field.value = value;
    field.setAttribute('aria-label', say('manualCopy'));
    sheet.setAttribute('aria-label', say('manualCopy'));
    panel.append(header, field);
    sheet.append(panel);
    document.body.append(sheet);
    sheet.addEventListener('close', () => {
      sheet.remove();
      button.focus({preventScroll:true});
    }, {once:true});
    sheet.showModal();
    field.select();
  }

  function copySourceConfig(items, button) {
    return copyText(JSON.stringify(items.map(({name,url}) => ({name,url})), null, 2), button);
  }

  function sourceCategoryName(category) {
    return zh() ? category.name : sourceCategoriesEN[category.id] || category.name;
  }

  function renderSourceCard(source) {
    const trialURL = new URL(source.url.replace('%@', 'Soulo'));
    const domain = trialURL.hostname.replace(/^www\./, '');
    const row = el('article', 'market-source-card');
    const identity = el('div', 'market-source-identity');
    const firstLetters = source.name.match(/[A-Za-z]+/g)?.slice(0, 2).map(word => word[0]).join('').toUpperCase();
    const mark = el('span', 'market-source-mark', firstLetters || Array.from(source.name)[0]);
    mark.setAttribute('aria-hidden', 'true');
    const path = sourceIcons.sources?.[domain];
    if (path) {
      const img = el('img');
      img.style.visibility = 'hidden';
      img.src = path;
      img.alt = '';
      img.loading = 'lazy';
      img.decoding = 'async';
      img.addEventListener('load', () => { img.style.visibility = ''; });
      img.addEventListener('error', () => img.remove());
      mark.append(img);
    }
    const name = el('div', 'market-source-name');
    name.append(el('h4', '', source.name), el('span', '', domain));
    identity.append(mark, name);
    const actions = el('div', 'market-source-actions');
    const trial = el('a', 'catalog-button', say('trialSearch'));
    trial.href = trialURL.href;
    trial.target = '_blank';
    trial.rel = souloOutboundRel(trial.href);
    actions.append(trial);
    if (window.souloCanAddSearchPlatform === true) {
      const apply = el('a', 'catalog-button', say('applyPlatform'));
      apply.href = `soulo://add-search-platform?template=${encodeURIComponent(source.url)}&name=${encodeURIComponent(source.name)}`;
      actions.append(apply);
    } else {
      const copy = el('button', 'catalog-button', say('copyConfig'));
      copy.type = 'button';
      copy.addEventListener('click', () => copySourceConfig([source], copy));
      actions.append(copy);
    }
    row.append(identity, actions);
    return row;
  }

  function renderSourceDirectory() {
    platformDirectory.hidden = state.module !== 'platform';
    if (platformDirectory.hidden) return;
    if (!sourceCatalog) {
      if (!sourceRequest) sourceRequest = loadSourceCatalog().then(renderSourceDirectory).catch(() => {
        sourceRequest = null;
        const retry = el('button', 'catalog-button', say('retry'));
        retry.type = 'button';
        retry.addEventListener('click', renderSourceDirectory);
        platformDirectory.replaceChildren(el('p', 'market-inline-note', say('error')), retry);
      });
      platformDirectory.replaceChildren(el('p', 'market-inline-note', say('loading')));
      return;
    }

    const heading = el('div', 'market-directory-top');
    const title = el('div');
    const h2 = el('h2', '', say('directory'));
    h2.id = 'market-platform-title';
    title.append(h2);
    const controls = el('div', 'market-directory-actions');
    const select = el('select');
    select.setAttribute('aria-label', say('categoryUse'));
    select.append(Object.assign(el('option', '', say('anyUse')), {value:''}));
    for (const category of sourceCatalog.categories) {
      select.append(Object.assign(el('option', '', sourceCategoryName(category)), {value:category.id}));
    }
    select.value = sourceCategory;
    select.addEventListener('change', () => {
      sourceCategory = select.value;
      saveFilters();
      renderSourceDirectory();
      platformDirectory.querySelector('select').focus({preventScroll:true});
    });
    const copy = el('button', 'catalog-button', say('copyResults'));
    copy.type = 'button';
    controls.append(select, copy);
    heading.append(title, controls);

    const terms = state.query.toLowerCase().split(/\s+/).filter(Boolean);
    const results = sourceCatalog.sources.filter(item => {
      const category = sourceCatalog.categories.find(c => c.id === item.category);
      return (!sourceCategory || item.category === sourceCategory)
        && terms.every(term => `${item.name} ${item.url} ${category?.name || ''} ${sourceCategoriesEN[item.category] || ''}`.toLowerCase().includes(term));
    });
    if (state.sort === 'name') results.sort((a,b) => a.name.localeCompare(b.name, zh() ? 'zh-CN' : 'en'));
    title.append(el('p', 'market-inline-note', say('directoryCount').replace('{n}', String(results.length))));
    copy.disabled = !results.length;
    copy.addEventListener('click', () => copySourceConfig(results, copy));
    const sections = [];
    for (const category of sourceCatalog.categories) {
      const items = results.filter(source => source.category === category.id);
      if (!items.length) continue;
      const section = el('section', 'market-source-group');
      const heading = el('h3', 'market-source-group-title');
      heading.id = `market-sources-${category.id}`;
      section.setAttribute('aria-labelledby', heading.id);
      const symbol = el('span', 'market-source-group-icon');
      symbol.innerHTML = sourceIcons.categories?.[category.id] || '';
      heading.append(symbol, document.createTextNode(sourceCategoryName(category)));
      const grid = el('div', 'market-sources-grid');
      grid.append(...items.map(renderSourceCard));
      section.append(heading, grid);
      sections.push(section);
    }
    platformDirectory.replaceChildren(heading, ...sections);
    if (!sections.length) platformDirectory.append(el('p', 'market-inline-note', say('noMatch')));
  }

  function visibleItems() {
    if (!state.blocked.length) return state.items;
    const set = new Set(state.blocked);
    return state.items.filter(item => !item.authorRef || !set.has(item.authorRef));
  }

  function render() {
    renderCategories();
    renderBlockedBar();
    renderSourceDirectory();
    list.dataset.category = state.module;
    const shown = visibleItems();
    const localCards = catalogCards();
    const cards = [...localCards, ...shown.map(card)];
    if (localCards.length && state.sort === 'name') {
      const name = node => node.querySelector('h2').textContent;
      cards.sort((a,b) => name(a).localeCompare(name(b), zh() ? 'zh-CN' : 'en'));
    }
    list.replaceChildren(...cards);
    list.setAttribute('aria-busy', String(state.phase === 'loading'));
    more.hidden = !state.cursor || state.phase === 'error';
    more.disabled = state.phase === 'loading';
    status.replaceChildren();
    status.dataset.error = String(state.phase === 'error');
    if (state.phase === 'loading') status.textContent = say('loading');
    else if (state.phase === 'error') {
      status.append(say('error') + ' ');
      const retry = el('button', 'catalog-button market-retry', say('retry'));
      retry.type = 'button';
      retry.addEventListener('click', () => load(state.items.length > 0));
      status.append(retry);
    } else if (state.module === 'platform' && shown.length) {
      status.append(el('h2', 'market-submissions-heading', say('marketPlatforms')));
    } else if (!cards.length && state.module !== 'platform') status.textContent = say(state.query ? 'noMatch' : 'empty');
  }

  let listController;
  async function load(append) {
    listController?.abort();
    const request = ++state.request;
    // The optional catalog must never hold up the main results or re-open a hidden category.
    if (state.module === 'webExtension' && !officialExtensions) {
      loadOfficialExtensions().then(() => {
        if (request === state.request && state.phase === 'ready' && state.visibleModules.includes('webExtension')) render();
      }).catch(() => {});
    }
    if (!append) { state.items = []; state.cursor = null; }
    state.phase = 'loading';
    render();
    const params = new URLSearchParams({ module: state.module, sort: state.sort, limit: '30' });
    if (state.query) params.set('q', state.query);
    if (append && state.cursor) params.set('cursor', state.cursor);
    const controller = listController = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    try {
      const response = await fetch(`${API}/works?${params}`, { credentials: 'omit', referrerPolicy: 'no-referrer', signal: controller.signal });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const data = await response.json();
      if (request !== state.request) return;
      if (!Array.isArray(data.items)) throw new Error('Malformed response');
      if (Array.isArray(data.visibleModules)) {
        state.visibleModules = MODULE_ORDER.filter(m => data.visibleModules.includes(m));
        if (!state.visibleModules.includes(state.module)) {
          if (state.visibleModules.length) {
            state.module = state.visibleModules[0];
            saveFilters();
            load(false);
          } else {
            state.items = [];
            state.cursor = null;
            state.phase = 'ready';
            render();
          }
          return;
        }
      }
      const valid = data.items.filter(item => item && item.module === state.module && installLink(item));
      const items = append ? state.items.concat(valid) : valid;
      state.items = [...new Map(items.map(item => [item.id, item])).values()];
      state.cursor = typeof data.nextCursor === 'string' ? data.nextCursor : null;
      state.phase = 'ready';
      render();
    } catch {
      if (request !== state.request) return;
      state.phase = 'error';
      render();
    } finally {
      clearTimeout(timer);
      if (listController === controller) listController = null;
    }
  }

  function saveFilters() {
    const url = new URL(location.href);
    url.searchParams.set('module', state.module);
    if (state.query) url.searchParams.set('q', state.query);
    else url.searchParams.delete('q');
    if (state.sort !== 'newest') url.searchParams.set('sort', state.sort);
    else url.searchParams.delete('sort');
    url.hash = state.module === 'platform' && sourceCategory ? `category-${sourceCategory}` : '';
    history.replaceState(history.state, '', url);
  }

  let detailController;
  let detailID;
  function dismissDetail() {
    detailController?.abort();
    detailID = null;
    state.activeDetail = null;
    if (zoomDialog?.open) zoomDialog.close();
    if (qrDialog?.open) qrDialog.close();
    if (dialog?.open) dialog.close();
  }

  function closeDialog() {
    dismissDetail();
    if (history.state?.marketDetailEntry) {
      history.back();
    } else {
      const url = new URL(location.href);
      url.searchParams.delete('work');
      if (/\/custom-market\/work\//i.test(url.pathname)) url.pathname = '/custom-market.html';
      history.replaceState(history.state, '', url);
    }
  }

  async function openDetail(workId, { selectCategory = false, fromCard = false } = {}) {
    if (!dialog || !dialogBody || !UUID.test(workId)) return;
    const id = workId.toLowerCase();
    if (fromCard) {
      const url = new URL(location.href);
      url.searchParams.set('work', id);
      history.pushState({ marketDetailEntry: true }, '', url);
    }
    detailController?.abort();
    const controller = detailController = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 15000);
    const isCurrent = () => detailController === controller && detailID === id && dialog.open;
    detailID = id;
    state.activeDetail = null;
    const loading = el('p', 'market-inline-note', say('loading'));
    loading.setAttribute('role', 'status');
    dialogBody.replaceChildren(detailHeading('Soulo'), loading);
    if (!dialog.open) dialog.showModal();
    try {
      const res = await fetch(`${API}/works/${id}`, { credentials: 'omit', referrerPolicy: 'no-referrer', signal: controller.signal });
      if (!isCurrent()) return;
      if (res.status === 410) {
        const data = await res.json().catch(() => null);
        if (isCurrent()) renderDetailError(say('revoked') + (data?.error?.message ? ` (${data.error.message})` : ''));
        return;
      }
      if (res.status === 404) { renderDetailError(say('unavailable')); return; }
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const work = await res.json();
      if (work.id !== id || !MODULE_ORDER.includes(work.module) || !installLink(work)) throw new Error('Mismatched work');
      if (work.module === 'webExtension') await loadOfficialExtensions().catch(() => {});
      if (!isCurrent()) return;
      const index = state.items.findIndex(item => item.id === work.id);
      if (index >= 0 && state.items[index].version !== work.version) {
        const {package: ignored, ...summary} = work;
        state.items[index] = summary;
        render();
      }
      if (selectCategory && state.visibleModules.includes(work.module) && state.module !== work.module) {
        state.module = work.module;
        saveFilters();
        load(false);
      }
      state.activeDetail = work;
      renderDetail(work);
    } catch {
      if (isCurrent()) renderDetailError(say('error'), () => openDetail(id, { selectCategory }));
    } finally {
      clearTimeout(timeout);
      if (detailController === controller) detailController = null;
    }
  }

  function detailHeading(name) {
    const head = el('div', 'market-dialog-head');
    const title = el('h2', '', name);
    title.id = 'market-dialog-title';
    const close = el('button', 'market-dialog-close', '×');
    close.type = 'button'; close.setAttribute('aria-label', say('close'));
    close.addEventListener('click', closeDialog);
    head.append(title, close);
    return head;
  }

  function renderDetailError(message, retry) {
    dialogBody.replaceChildren(detailHeading('Soulo'), el('p', 'market-inline-note error', message));
    if (retry) {
      const button = el('button', 'catalog-button', say('retry'));
      button.type = 'button';
      button.addEventListener('click', retry);
      dialogBody.append(button);
    }
  }

  function workPrompt(work) {
    const pkg = work.package;
    const content = pkg?.[work.module];
    const text = work.module === 'home' || work.module === 'newTab'
      ? content?.html
      : work.module === 'script'
        ? content?.source || (content?.sourceURL && JSON.stringify(content, null, 2))
        : content && JSON.stringify(content, null, 2);
    if (!text) return null;
    const reference = (work.module === 'webExtension' && !content.manifest)
      || (work.module === 'script' && !content.source && content.sourceURL);
    const intro = zh()
      ? `请帮我修改 Soulo 的${modName(work.module)}「${work.name}」。先问我想改什么，再给我一份完整、可导入 Soulo 的结果。保留原格式、Soulo 接口和所需权限。`
      : `Help me edit the Soulo ${modName(work.module)} “${work.name}”. Ask what I want to change, then return a complete result I can import into Soulo. Preserve the format, Soulo interfaces and required permissions.`;
    const scope = reference
      ? (zh() ? '这份配置指向原始安装地址。修改源码需要我提供有权分享的源文件。' : 'This configuration links to the original install source. Ask me for source files I can share before editing the code.')
      : (zh() ? '以下是作品的源内容。' : 'Here is the original source.');
    return `${intro}

${scope}

${text}`;
  }

  function showPreview(work, url) {
    const title = el('h2','market-search-label',work.name);
    title.id = 'market-zoom-title';
    const image = el('img');
    image.alt = work.name;
    image.src = url;
    const close = el('button','market-dialog-close','×');
    close.type = 'button';
    close.setAttribute('aria-label',say('close'));
    close.addEventListener('click', () => zoomDialog.close());
    zoomDialog.replaceChildren(title,close,image);
    zoomDialog.showModal();
  }

  function renderDetail(work) {
    const nodes = [detailHeading(work.name)];
    const intro = el('div','market-work-intro');
    intro.dataset.module = work.module;
    const source = httpsSource(work.sourceURL || work.package?.script?.sourceURL || work.package?.webExtension?.installURL);
    const official = work.module === 'webExtension' ? officialExtensions?.byURL.get(source) : null;
    const previewUrl = official?.icon || resolvePreviewURL(work);
    if (previewUrl) {
      const frame = el('button','market-dialog-preview');
      frame.type = 'button';
      frame.setAttribute('aria-label',say('zoom'));
      const img = el('img');
      img.alt = work.name;
      img.referrerPolicy = 'no-referrer';
      img.addEventListener('error', () => frame.remove(), {once:true});
      img.src = previewUrl;
      frame.addEventListener('click', () => showPreview(work,previewUrl));
      frame.append(img,symbol('expand'));
      intro.append(frame);
    }
    const info = el('div','market-detail-info');
    intro.append(info);
    nodes.push(intro);
    info.append(badgesFor(work));
    const summary = workSummary(work, official);
    if (summary) info.append(el('p','extension-description',summary));
    if (official) {
      const features = (zh() ? official.tested : official.tested_en) || [];
      const checks = el('ul','extension-tested');
      features.forEach(feature => checks.append(el('li','',feature)));
      info.append(checks,el('p','market-inline-note', say('testedOn') + ' · ' + official.version + ' / Soulo ' + (official.souloVersion || officialExtensions.minVersion)));
      const note = zh() ? official.note : official.note_en;
      if (note) info.append(el('p', 'market-compatibility-note', note));
      if (official.preferredURL) info.append(preferredStoreLink(official));
    }

    const dl = el('dl', 'market-meta-list');
    const addMeta = (k, v) => {
      dl.append(el('dt', '', k));
      const dd = el('dd');
      if (v instanceof Node) dd.append(v); else dd.textContent = v;
      dl.append(dd);
    };
    addMeta(say('author'), work.authorName);
    addMeta(work.module === 'webExtension' ? (zh() ? '投稿版本' : 'Listing version') : say('version'), `v${work.version}`);
    if (Number.isSafeInteger(work.installCount))
      addMeta(zh() ? '安装次数' : 'Installs', new Intl.NumberFormat(zh() ? 'zh-CN' : 'en').format(work.installCount));
    addMeta(say('rating'), work.contentRating === 'teen' ? say('ratingTeen') : say('ratingEveryone'));
    addMeta(say('needs'), work.minSouloVersion);
    addMeta(say('size'), formatBytes(work.packageBytes));
    if (work.packageSha256) addMeta(say('integrity'), el('code', '', work.packageSha256));
    info.append(dl);

    const permBox = el('div', 'market-perm-box');
    permBox.append(el('h3', '', say('permissionsTitle')));
    if (work.hasScript) permBox.append(el('p', 'market-inline-note', say('scriptWarn')));
    const perms = Array.isArray(work.permissions) ? work.permissions : [];
    const sites = Array.isArray(work.sites) ? work.sites : [];
    if (work.sourceURL) {
      permBox.append(el('p', 'market-inline-note', say('storePermissions')));
    } else if (!perms.length && !sites.length) {
      permBox.append(el('p', 'market-inline-note', say('noExtraPerms')));
    } else {
      if (perms.length) {
        permBox.append(el('strong', '', say('permsLabel')));
        const ul = el('ul');
        perms.forEach(p => ul.append(el('li', '', p)));
        permBox.append(ul);
      }
      if (sites.length) {
        permBox.append(el('strong', '', say('sitesLabel')));
        const ul = el('ul');
        sites.forEach(s => ul.append(el('li', '', s)));
        permBox.append(ul);
      }
    }
    nodes.push(permBox);

    const actions = el('div', 'market-detail-actions');
    const link = installLink(work);
    if (link) {
      const install = el('a', 'catalog-button primary', say('install'));
      install.href = link;
      install.dataset.installWork = work.id;
      actions.append(install, scanButton(work));
    }
    const app = el('a', 'catalog-button', say('getApp'));
    app.href = APP_STORE; app.target = '_blank'; app.rel = souloOutboundRel(app.href);
    actions.append(app);
    const prompt = workPrompt(work);
    if (prompt) {
      const copy = el('button', 'catalog-button', say('copyPrompt'));
      copy.type = 'button';
      copy.addEventListener('click', () => copyText(prompt, copy));
      actions.append(copy);
    }
    info.append(actions);
    if (source) {
      const link = el('a', 'market-qr-link', say('sourceLink'));
      link.href = source;
      link.target = '_blank';
      link.rel = souloOutboundRel(link.href);
      info.append(link);
    }

    // Governance: report + block author
    const gov = el('div', 'market-report-box');
    const govRow = el('div', 'market-gov-row');
    const reportToggle = el('button', 'catalog-button', say('reportOpen'));
    reportToggle.type = 'button';
    govRow.append(reportToggle);

    if (work.authorRef) {
      const isBlocked = state.blocked.includes(work.authorRef);
      const blockBtn = el('button', 'catalog-button', say(isBlocked ? 'unblockAuthor' : 'blockAuthor'));
      blockBtn.type = 'button';
      blockBtn.addEventListener('click', () => {
        if (state.blocked.includes(work.authorRef)) {
          state.blocked = state.blocked.filter(x => x !== work.authorRef);
        } else {
          state.blocked = [...state.blocked, work.authorRef];
        }
        saveBlocked(state.blocked);
        render();
        renderDetail(work);
      });
      govRow.append(blockBtn);
    }
    gov.append(govRow);

    const form = el('form', 'market-report-form');
    form.hidden = true;
    const catSelect = el('select');
    REPORT_CATEGORIES.forEach(([value, labelZh, labelEn]) => {
      const opt = el('option', '', zh() ? labelZh : labelEn);
      opt.value = value;
      catSelect.append(opt);
    });
    const detailInput = el('textarea');
    detailInput.maxLength = 1000;
    detailInput.placeholder = say('reportDetailPlaceholder');
    const contactInput = el('input');
    contactInput.maxLength = 200;
    contactInput.placeholder = say('reportContactPlaceholder');
    const sendBtn = el('button', 'catalog-button primary', say('reportSubmit'));
    sendBtn.type = 'submit';
    const reportMsg = el('p', 'market-inline-note');
    form.append(catSelect, detailInput, contactInput, sendBtn, reportMsg);
    reportToggle.addEventListener('click', () => { form.hidden = !form.hidden; });
    form.addEventListener('submit', async ev => {
      ev.preventDefault();
      sendBtn.disabled = true;
      reportMsg.className = 'market-inline-note';
      reportMsg.textContent = say('loading');
      try {
        const res = await fetch(`${API}/works/${work.id}/reports`, {
          method: 'POST',
          credentials: 'omit',
          referrerPolicy: 'no-referrer',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            version: work.version,
            category: catSelect.value,
            detail: detailInput.value.trim(),
            contact: contactInput.value.trim() || undefined
          })
        });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        reportMsg.className = 'market-inline-note ok';
        reportMsg.textContent = say('reportSent');
        detailInput.value = '';
      } catch {
        reportMsg.className = 'market-inline-note error';
        reportMsg.textContent = say('reportFail');
      } finally { sendBtn.disabled = false; }
    });
    gov.append(form);
    nodes.push(gov);

    dialogBody.replaceChildren(...nodes);
    dialog.scrollTop = 0;
  }

  for (const modal of [zoomDialog, qrDialog]) {
    modal.addEventListener('click', event => { if (event.target === modal) modal.close(); });
  }
  if (dialog) {
    dialog.addEventListener('cancel', event => { event.preventDefault(); closeDialog(); });
    dialog.addEventListener('click', ev => { if (ev.target === dialog) closeDialog(); });
  }

  let timer;
  function applySearch() {
    const query = search.value.trim();
    if (query === state.query) return;
    state.query = query;
    saveFilters();
    load(false);
  }
  search.addEventListener('input', () => {
    clearTimeout(timer);
    timer = setTimeout(applySearch, 300);
  });
  search.form?.addEventListener('submit', event => {
    event.preventDefault();
    clearTimeout(timer);
    applySearch();
    search.blur();
  });
  if (sortEl) {
    sortEl.addEventListener('change', () => {
      state.sort = sortEl.value || 'newest';
      saveFilters();
      load(false);
    });
  }
  more.addEventListener('click', () => load(true));

  function applyLanguage() {
    const placeholder = zh() ? search.dataset.placeholderZh : search.dataset.placeholderEn;
    if (placeholder) search.placeholder = placeholder;
    if (sortEl) {
      const labels = { newest: say('sortNewest'), updated: say('sortUpdated'), name: say('sortName') };
      sortEl.querySelectorAll('option').forEach(opt => { if (labels[opt.value]) opt.textContent = labels[opt.value]; });
    }
    render();
    if (state.activeDetail && dialog?.open) renderDetail(state.activeDetail);
  }
  window.addEventListener('soulo:langchange', applyLanguage);

  // Check initial work deep link (?work=<uuid> or /custom-market/work/<uuid>)
  function currentWork() {
    const pathMatch = /\/custom-market\/work\/([0-9a-f-]{36})$/i.exec(location.pathname);
    const id = new URLSearchParams(location.search).get('work') || pathMatch?.[1];
    return id && UUID.test(id) ? id.toLowerCase() : null;
  }
  window.addEventListener('popstate', () => {
    const id = currentWork();
    if (!id) dismissDetail();
    else if (id !== detailID) openDetail(id);
  });
  const initialWork = currentWork();
  const initialModule = queryParams.get('module');
  if (initialModule && MODULE_ORDER.includes(initialModule)) state.module = initialModule;
  else if (requestedCategory) state.module = 'platform';
  state.query = (queryParams.get('q') || '').trim().slice(0, 60);
  const initialSort = queryParams.get('sort');
  if (['newest', 'updated', 'name'].includes(initialSort)) state.sort = initialSort;
  search.value = state.query;
  if (sortEl) sortEl.value = state.sort;

  applyLanguage();
  load(false);
  if (initialWork) openDetail(initialWork, { selectCategory: !initialModule });
})();
