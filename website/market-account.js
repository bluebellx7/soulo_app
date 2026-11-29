(() => {
  'use strict';

  const $ = id => document.getElementById(id);
  const page = $('main-content')?.dataset.authorPage;
  const body = $('market-account-body');
  const heading = $('market-account-title');
  const message = $('market-account-status');
  const parameters = new URLSearchParams(location.search);
  const apiOverride = parameters.get('api') || '';
  const localAPI = ['localhost', '127.0.0.1'].includes(location.hostname)
    && /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?\/api\/soulo\/custom-market\/v1$/.test(apiOverride);
  function marketURL(path, values = {}) {
    const url = new URL(path, location.href);
    for (const [key, value] of Object.entries(values)) url.searchParams.set(key, value);
    if (localAPI) url.searchParams.set('api', apiOverride);
    return url.href;
  }
  for (const link of document.querySelectorAll('[data-market-link]')) link.href = marketURL(link.href);
  if (!page) return;
  const base = localAPI ? apiOverride : 'https://api2.dkluge.com/api/soulo/custom-market/v1';
  const api = base + '/account/web';
  const t = (zh, en) => document.documentElement.lang?.startsWith('en') ? en : zh;
  const modules = {
    home:['首页','Home'], newTab:['新标签页','New Tab'], widget:['小组件','Widget'],
    platform:['搜索平台','Search Platform'], script:['用户脚本','User Script'], webExtension:['浏览器扩展','Browser Extension']
  };
  const states = {
    pending:['审核中','In review'], approved:['已上架','Published'], rejected:['已退回','Changes requested'],
    withdrawn:['已撤回','Withdrawn'], unpublished:['已下架','Unpublished'],
    revoked:['已停用','Disabled'], superseded:['已被更新','Superseded']
  };
  let account = null;
  let ready = false;
  let submissionNotice = parameters.get('submitted') === '1';
  let loginTab = 'qr';
  let generation = 0;
  let pair = null;
  let pollTimer;
  let appleEnabled = false;
  let qrStarting;
  let draft;

  function element(tag, className, value) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (value !== undefined) node.textContent = value;
    return node;
  }
  function button(label, act, primary = false) {
    const node = element('button','catalog-button' + (primary ? ' primary' : ''),label);
    node.type = 'button';
    if (act) node.addEventListener('click', act);
    return node;
  }
  function paragraph(zh, en) { return element('p','',t(zh,en)); }
  function status(value = '', isError = false) {
    message.hidden = !value;
    message.textContent = value;
    message.toggleAttribute('data-error', isError);
  }
  async function request(path, payload, signal) {
    const response = await fetch(api + path, {
      credentials:'include', cache:'no-store', signal,
      ...(payload === undefined ? {} : {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(payload)})
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) {
      const error = new Error(data.error?.message || data.message || 'HTTP ' + response.status);
      error.status = response.status;
      error.code = data.error?.code;
      error.field = data.error?.field;
      throw error;
    }
    return data;
  }
  function errorText(error) {
    if (error.code === 'PAIR_EXPIRED') return t('二维码已过期，请重新获取。','QR code expired. Generate a new one.');
    if (error.code === 'INVALID_EMAIL_CODE') return t('验证码无效或已过期。','The code is invalid or expired.');
    if (error.status === 429) return t('操作过于频繁，请稍后再试。','Too many attempts. Try again later.');
    if (error.code === 'PENDING_EXISTS') return t('已有待审版本，请从「我的投稿」打开它。','Open the version in review from My submissions.');
    if (error.status === 413) return t('作品包或预览图过大。','The package or preview is too large.');
    if (error.field) return t('请检查 ','Check ') + error.field + ' · ' + error.message;
    return t('操作未完成，请重试。','Could not complete the request. Try again.');
  }
  function stopPair() {
    clearTimeout(pollTimer);
    if (pair) {
      const old = pair;
      pair = null;
      void request('/qr/cancel', {ticket:old.ticket}).catch(() => {});
    }
  }
  function renderPage() {
    if (!account) renderLogin();
    else if (page === 'mine') renderMine();
    else if (draft || !parameters.has('work')) renderPublish();
    else void loadRevision();
  }
  function pane(title) {
    generation++;
    stopPair();
    heading.textContent = title;
    document.title = title + ' · Soulo';
    document.querySelector('.market-account-head').after(message);
    status();
    const node = element('div','market-account-pane');
    body.replaceChildren(node);
    body.setAttribute('aria-busy', 'false');
    return node;
  }
  function signedIn(user) {
    pair = null;
    account = user;
    renderPage();
  }
  function qrCanvas(value) {
    const code = window.qrcode(0, 'M');
    code.addData(value);
    code.make();
    const canvas = element('canvas');
    canvas.setAttribute('role','img');
    canvas.setAttribute('aria-label',t('Soulo 登录二维码','Soulo sign-in QR code'));
    const count = code.getModuleCount();
    const scale = 5;
    canvas.width = canvas.height = (count + 8) * scale;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = '#fff';
    ctx.fillRect(0,0,canvas.width,canvas.height);
    ctx.fillStyle = '#181725';
    for (let row = 0; row < count; row++) {
      for (let col = 0; col < count; col++) {
        if (code.isDark(row,col)) ctx.fillRect((col+4)*scale,(row+4)*scale,scale,scale);
      }
    }
    return canvas;
  }
  function renderLogin() {
    const node = pane(t('登录 Soulo 市场','Sign in to Soulo Market'));
    const tabs = element('div','market-login-tabs');
    for (const [tab, label] of [['qr',t('Soulo 扫码','Scan with Soulo')],['email',t('邮箱验证码','Email code')]]) {
      const choice = button(label,() => { loginTab = tab; renderLogin(); });
      choice.setAttribute('aria-pressed', String(loginTab === tab));
      tabs.append(choice);
    }
    node.append(tabs);
    if (loginTab === 'qr') renderQR(node);
    else renderEmail(node);
    if (appleEnabled) prepareApple(node);
  }
  async function renderQR(node) {
    const content = element('div','market-account-pane');
    node.append(content);
    const retry = button(t('获取新二维码','Get a new QR code'),renderLogin);
    const current = generation;
    content.append(paragraph('正在生成二维码…','Generating QR code…'));
    try {
      // Queue creation requests so an older response cannot replace the latest pairing cookie.
      const next = (qrStarting ?? Promise.resolve()).catch(() => {}).then(() =>
        current === generation ? request('/qr', {}) : null);
      qrStarting = next;
      const pending = await next;
      if (!pending || current !== generation) return;
      pair = pending;
      const digits = element('strong','market-pair-digits',pair.code);
      const seconds = element('p','','');
      const box = element('div','market-pair-content');
      const instructions = element('div');
      instructions.append(paragraph('在 Soulo 中打开「扫一扫」，核对验证码后确认登录。','Open the scanner in Soulo, compare the code, then approve.'),digits,seconds);
      const actions = element('div','market-account-actions');
      if (/iPhone|iPad|iPod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
        const link = element('a','catalog-button',t('打开 Soulo','Open Soulo'));
        if (/^soulo:\/\/custom-market\/login\/[A-Za-z0-9_-]{32}$/.test(pair.url)) {
          link.href = pair.url;
          actions.append(link);
        }
      }
      actions.append(retry);
      instructions.append(actions);
      box.append(qrCanvas(pair.url),instructions);
      content.replaceChildren(box);
      async function poll() {
        if (generation !== current || !pair) return;
        const left = Math.max(0, Math.ceil((pair.expiresAt - Date.now()) / 1000));
        seconds.textContent = left
          ? t('有效期剩余 ','Expires in ') + Math.floor(left/60) + ':' + String(left%60).padStart(2,'0')
          : t('二维码已过期。','QR code expired.');
        if (!left) return;
        try {
          const result = await request('/qr/poll',{ticket:pending.ticket});
          if (generation !== current) return;
          if (result.status === 'approved') {
            signedIn({displayName:result.displayName});
            return;
          }
        } catch (error) {
          if (generation !== current) return;
          if (error.status === 410) {
            seconds.textContent = errorText(error);
            return;
          }
        }
        if (generation === current) pollTimer = setTimeout(poll, 1500);
      }
      void poll();
    } catch (error) {
      if (generation !== current) return;
      stopPair();
      content.replaceChildren(retry);
      status(errorText(error), true);
    }
  }
  function field(label, input, help) {
    const row = element('label','market-account-field');
    row.append(element('span','',label),input);
    if (help) row.append(element('small','',help));
    return row;
  }
  function input(type, value) {
    const node = element('input');
    node.type = type;
    if (value) node.value = value;
    return node;
  }
  function renderEmail(node) {
    const form = element('form','market-account-form');
    const email = input('email');
    email.required = true;
    email.maxLength = 254;
    email.autocomplete = 'email';
    email.autocapitalize = 'none';
    const code = input('text');
    code.required = true;
    code.maxLength = 6;
    code.pattern = '[0-9]{6}';
    code.inputMode = 'numeric';
    code.autocomplete = 'one-time-code';
    const codeField = field(t('验证码','Code'),code);
    const current = generation;
    const send = button(t('发送验证码','Send code'),async () => {
      if (!email.reportValidity()) return;
      send.disabled = true;
      status();
      try {
        await request('/email/send',{email:email.value.trim()});
        if (current !== generation) return;
        codeField.hidden = verify.hidden = false;
        code.focus();
        status(t('如果该邮箱已验证，请查收验证码。','If this address is verified, check your inbox for the code.'));
        setTimeout(() => { send.disabled = false; }, 60000);
      } catch (error) {
        if (current !== generation) return;
        status(errorText(error),true);
        send.disabled = false;
      }
    });
    const verify = button(t('登录','Sign in'),null,true);
    verify.type = 'submit';
    codeField.hidden = verify.hidden = true;
    const actions = element('div','market-account-actions');
    actions.append(send,verify);
    form.append(field(t('已验证的邮箱','Verified email'),email),codeField,actions);
    form.addEventListener('submit',async event => {
      event.preventDefault();
      if (verify.hidden) return;
      verify.disabled = true;
      status();
      try {
        const user = await request('/email/verify',{email:email.value.trim(),code:code.value.trim()});
        if (current === generation) signedIn(user);
      } catch (error) {
        if (current === generation) status(errorText(error),true);
      } finally { verify.disabled = false; }
    });
    node.append(paragraph('请输入账号已验证且能收信的邮箱。','Enter the verified email that receives mail for your account.'),form);
  }
  let appleSDK;
  function loadApple() {
    if (!appleSDK) {
      appleSDK = new Promise((resolve,reject) => {
        const script = element('script');
        script.src = 'https://appleid.cdn-apple.com/appleauth/static/jsapi/appleid/1/en_US/appleid.auth.js';
        script.addEventListener('load',()=> resolve(window.AppleID),{once:true});
        script.addEventListener('error',reject,{once:true});
        document.head.append(script);
      }).catch(error => { appleSDK = null; throw error; });
    }
    return appleSDK;
  }
  function prepareApple(node) {
    const current = generation;
    let attempt;
    async function prepare() {
      const [sdk, config] = await Promise.all([loadApple(),request('/apple',{})]);
      if (generation !== current) return;
      sdk.auth.init({clientId:config.clientID,scope:'name email',redirectURI:location.origin + '/custom-market.html',
        state:config.state,nonce:config.nonce,usePopup:true});
      attempt = {sdk,state:config.state};
      control.disabled = false;
    }
    const control = button(t('通过 Apple 登录','Sign in with Apple'),async () => {
      if (!attempt || generation !== current) return;
      control.disabled = true;
      try {
        const result = await attempt.sdk.auth.signIn();
        if (generation !== current) return;
        if (result.authorization.state !== attempt.state) throw Error('state');
        const user = await request('/apple/verify',{state:attempt.state, identityToken:result.authorization.id_token});
        if (generation === current) signedIn(user);
      } catch {
        if (generation === current) {
          status(t('Apple 登录未完成，请重试。','Apple sign-in was not completed. Try again.'),true);
          void prepare().catch(() => { control.disabled = true; });
        }
      }
    });
    control.disabled = true;
    node.append(control);
    void prepare().catch(() => { control.hidden = true; });
  }

  function listItem(work, version, current) {
    const article = element('article','market-account-entry');
    const label = work.module in modules ? t(...modules[work.module]) : work.module;
    const state = name => Object.hasOwn(states,name) ? t(...states[name]) : name;
    const installs = new Intl.NumberFormat(document.documentElement.lang).format(work.installCount ?? 0);
    const header = element('header','market-entry-head');
    const labelGroup = element('div','');
    labelGroup.append(element('h3','',version.name),
      element('small','market-entry-meta',`${label} · v${version.version} · ${installs} ${t('次安装','installs')}`));
    const pill = element('span','market-entry-state',state(version.status));
    pill.dataset.state = version.status;
    header.append(labelGroup,pill);
    article.append(header);
    const reason = version.rejectReason || version.revokedReason;
    if (reason) article.append(element('p','market-account-reason',reason));
    const actions = element('div','market-account-actions');
    if (work.publishedVersion) {
      const view = element('a','catalog-button',t('查看上架作品','View published work'));
      view.href = marketURL('custom-market.html', {work:work.workId});
      actions.append(view);
    }
    if (version.status !== 'revoked') {
      const edit = element('a','catalog-button',version.status === 'rejected'
        ? t('修改后重新投稿','Revise and resubmit')
        : version.status === 'pending' ? t('编辑待审版本','Edit version in review') : t('编辑新版本','Edit a new version'));
      edit.href = marketURL('market-publish.html', {work:work.workId});
      actions.append(edit);
    }
    if (version.status === 'pending') {
      const withdraw = button(t('撤回','Withdraw'),async () => {
        if (!window.confirm(t('撤回这个待审版本？','Withdraw this version from review?'))) return;
        withdraw.disabled = true;
        try {
          await request(`/submissions/${work.workId}/versions/${version.version}/withdraw`,{});
          if (generation === current) renderMine();
        } catch (error) {
          if (generation === current) handleAccountError(error);
        } finally { withdraw.disabled = false; }
      });
      actions.append(withdraw);
    }
    if (actions.childNodes.length) article.append(actions);
    if (work.versions.length > 1) {
      const history = element('details');
      const items = element('ol');
      for (const row of work.versions.slice(1)) {
        let text = `v${row.version} · ${state(row.status)}`;
        const note = row.rejectReason || row.revokedReason;
        if (note) text += ' · ' + note;
        items.append(element('li','market-account-reason',text));
      }
      history.append(element('summary','',t('历史版本','Version history')),items);
      article.append(history);
    }
    return article;
  }
  async function renderMine() {
    const node = pane(t('我的投稿','My submissions'));
    if (submissionNotice) {
      status(t('已提交审核。','Submitted for review.'));
      submissionNotice = false;
      const url = new URL(location.href);
      url.searchParams.delete('submitted');
      history.replaceState(history.state,'',url);
    }
    const current = generation;
    const logout = button(t('退出登录','Sign out'),async () => {
      logout.disabled = true;
      try {
        await request('/logout',{});
        if (current !== generation) return;
        account = null;
        draft = null;
        renderLogin();
      } catch (error) {
        if (current === generation) status(errorText(error),true);
      } finally { logout.disabled = false; }
    });
    const profile = element('div','market-account-profile');
    profile.append(element('span','market-profile-name',account.displayName),logout);
    const loading = paragraph('正在加载投稿…','Loading submissions…');
    node.append(profile,loading);
    try {
      const result = await request('/submissions');
      if (current !== generation) return;
      const list = element('div','market-account-history');
      for (const work of result.items) if (work.versions?.length) list.append(listItem(work,work.versions[0],current));
      if (list.childNodes.length) loading.replaceWith(list);
      else {
        const empty = element('div','market-account-empty');
        empty.append(element('h2','',t('还没有投稿','You haven’t submitted any works')),
          paragraph('提交作品后，可以在这里查看审核进度。','Review progress will appear here after you submit a work.'));
        const publish = element('a','catalog-button',t('发布第一件作品','Publish your first work'));
        publish.href = marketURL('market-publish.html');
        empty.append(publish);
        loading.replaceWith(empty);
      }
    } catch (error) {
      if (current === generation) {
        loading.replaceWith(button(t('重新加载','Reload'),() => renderMine()));
        handleAccountError(error);
      }
    }
  }

  function handleAccountError(error) {
    if (error.status === 401) {
      account = null;
      renderLogin();
      status(t('会话已过期，请重新登录。','Your session expired. Sign in again.'));
    } else status(errorText(error),true);
  }
  function option(value, label) {
    const node = element('option','',label);
    node.value = value;
    return node;
  }
  const sourceHints = {
    home:['粘贴首页 HTML 或完整作品包。','Paste Home HTML or a complete market package.'],
    newTab:['粘贴新标签页 HTML 或完整作品包。','Paste New Tab HTML or a complete market package.'],
    widget:['粘贴小组件 JSON 或完整作品包。','Paste widget JSON or a complete market package.'],
    platform:['粘贴含 name、url 的搜索平台 JSON。','Paste a platform JSON object with name and url.'],
    script:['粘贴带元数据和 @match 的 JavaScript，或完整作品包。','Paste JavaScript with metadata and @match, or a complete market package.'],
    webExtension:['粘贴官方扩展商店链接，或导入完整作品包。','Paste an official extension store URL, or import a complete market package.']
  };
  function encodePackage(module, source) {
    let json;
    if (source.startsWith('{')) {
      try { json = JSON.parse(source); } catch { throw Error(t('源内容的 JSON 格式有误。','Invalid source JSON.')); }
      if (json?.schema === 'soulo.custom.v1') {
        if (json.module !== module) throw Error(t('作品包的类型与所选分类不一致。','The package type differs from the selected category.'));
        return json;
      }
    }
    const pkg = {schema:'soulo.custom.v1',module,minSouloVersion:'1.2.23'};
    switch (module) {
      case 'home':
      case 'newTab': pkg[module] = {html:source}; break;
      case 'script': pkg.script = {source}; break;
      case 'webExtension': pkg.webExtension = json || {installURL:source}; break;
      case 'widget':
      case 'platform':
        if (!json) throw Error(t('请填写有效的 JSON。','Enter valid JSON.'));
        pkg[module] = json;
        break;
      default: throw Error(t('请选择作品类型。','Select a category.'));
    }
    return pkg;
  }
  async function previewImage(file) {
    if (!['image/png','image/jpeg','image/webp'].includes(file.type) || file.size > 12 * 1024 * 1024)
      throw Error(t('请选择 12 MB 以内的 JPG、PNG 或 WebP。','Choose a JPG, PNG or WebP under 12 MB.'));
    const url = URL.createObjectURL(file);
    try {
      const image = new Image();
      image.src = url;
      await image.decode();
      if (Math.min(image.naturalWidth,image.naturalHeight) < 64)
        throw Error(t('预览图的宽高至少为 64 像素。','The preview must be at least 64 pixels wide and tall.'));
      const canvas = element('canvas');
      const scale = Math.min(1,1000 / Math.max(image.naturalWidth,image.naturalHeight));
      canvas.width = Math.max(64,Math.round(image.naturalWidth*scale));
      canvas.height = Math.max(64,Math.round(image.naturalHeight*scale));
      const ctx = canvas.getContext('2d');
      ctx.fillStyle = '#fff';
      ctx.fillRect(0,0,canvas.width,canvas.height);
      ctx.drawImage(image,0,0,canvas.width,canvas.height);
      for (const quality of [.88,.76,.62,.45,.3]) {
        const encoded = canvas.toDataURL('image/jpeg',quality);
        const dataBase64 = encoded.split(',')[1];
        if (dataBase64 && dataBase64.length <= 270000) return {mimeType:'image/jpeg',dataBase64};
      }
      throw Error(t('预览图压缩后仍然过大。','The compressed preview is too large.'));
    } finally { URL.revokeObjectURL(url); }
  }
  async function loadRevision() {
    const node = pane(t('提交新版本','Submit a new version'));
    const current = generation;
    node.append(paragraph('正在读取作品源内容…','Loading work source…'));
    try {
      const {items} = await request('/submissions');
      if (generation !== current) return;
      const work = items.find(item => item.workId === parameters.get('work'));
      const version = work?.versions?.[0];
      if (!version || version.status === 'revoked') {
        node.replaceChildren(paragraph('这件作品无法编辑。','This work is unavailable for editing.'));
        return;
      }
      const pkg = await request(`/submissions/${work.workId}/versions/${version.version}/package`);
      if (generation !== current) return;
      draft = {module:work.module, name:version.name, summary:version.summary, authorName:version.authorName,
        contentRating:version.contentRating, source:JSON.stringify(pkg,null,2), workId:work.workId,
        ...(version.status === 'pending' ? {replacesPendingVersion:version.version} : {})};
      renderPublish();
    } catch (error) {
      if (generation !== current) return;
      node.replaceChildren(button(t('重新加载','Reload'),loadRevision));
      handleAccountError(error);
    }
  }

  function renderPublish() {
    const values = draft ??= {module:'home', name:'', summary:'', authorName:account.displayName,
      contentRating:'everyone', source:''};
    const node = pane(values.workId ? t('提交新版本','Submit a new version') : t('发布作品','Publish a work'));
    const current = generation;
    const form = element('form','market-account-form');
    const category = element('select');
    for (const [key, label] of Object.entries(modules)) category.append(option(key,t(...label)));
    category.value = values.module;
    category.disabled = !!values.workId;
    const name = input('text',values.name); name.required = true; name.minLength = 2; name.maxLength = 40;
    const author = input('text',values.authorName); author.required = true; author.maxLength = 30;
    const summary = input('text',values.summary); summary.maxLength = 120;
    const rating = element('select');
    rating.append(option('everyone',t('全年龄','Everyone')),option('teen',t('青少年','Teen')));
    rating.value = values.contentRating;
    const source = element('textarea');
    source.setAttribute('aria-label',t('源内容','Source'));
    source.setAttribute('aria-describedby','market-source-hint');
    source.value = values.source; source.required = true; source.spellcheck = false;
    source.autocapitalize = 'off';
    const explanation = element('small','market-source-hint',t(...sourceHints[values.module]));
    explanation.id = 'market-source-hint';
    function updateDraft() {
      Object.assign(values,{module:category.value,name:name.value,authorName:author.value,summary:summary.value,
        contentRating:rating.value,source:source.value});
      explanation.textContent = t(...sourceHints[values.module]);
    }
    form.addEventListener('input',updateDraft);
    const importFile = input('file');
    importFile.accept = '.html,.htm,.json,.js,.txt,text/html,application/json,text/javascript,text/plain';
    importFile.hidden = true;
    const importLabel = element('small','market-import-filename');
    importLabel.hidden = true;
    const chooseSource = button(t('导入文件','Import file'),() => importFile.click());
    importFile.addEventListener('change',async () => {
      try {
        const file = importFile.files[0];
        if (!file) return;
        if (file.size > 2 * 1024 * 1024) throw Error(t('源文件需小于 2 MB。','Use a source file under 2 MB.'));
        const contents = await file.text();
        if (generation !== current) return;
        source.value = contents;
        importLabel.textContent = file.name;
        importLabel.hidden = false;
        updateDraft();
        status();
      } catch (error) { if (generation === current) status(error.message,true); }
      finally { importFile.value = ''; }
    });
    const imageFile = input('file');
    imageFile.accept = 'image/png,image/jpeg,image/webp';
    const thumb = element('img','market-account-preview');
    thumb.alt = t('作品预览','Work preview');
    function showPreview() {
      thumb.hidden = !values.previewImage;
      if (values.previewImage) thumb.src = 'data:image/jpeg;base64,' + values.previewImage.dataBase64;
      else thumb.removeAttribute('src');
    }
    showPreview();
    const save = button(t('提交审核','Submit for review'),null,true);
    save.type = 'submit';
    imageFile.addEventListener('change',async () => {
      if (!imageFile.files[0]) return;
      save.disabled = true;
      try {
        values.previewImage = await previewImage(imageFile.files[0]);
        if (generation === current) {
          showPreview();
          removeImage.hidden = false;
          status();
        }
      } catch (error) {
        if (generation === current) status(error.message,true);
      } finally { save.disabled = false; imageFile.value = ''; }
    });
    const removeImage = button(t('移除预览图','Remove preview'),() => {
      delete values.previewImage;
      showPreview();
      removeImage.hidden = true;
    });
    removeImage.hidden = !values.previewImage;
    const meta = element('div','market-account-grid');
    meta.append(field(t('类型','Category'),category),field(t('内容分级','Rating'),rating),
      field(t('作品名称','Work name'),name),field(t('作者名','Author name'),author));
    const layout = element('div','market-publish-layout');
    const editor = element('section','market-publish-section market-source-editor');
    const sourceTools = element('div','market-source-tools');
    sourceTools.append(element('h2','',t('源内容','Source')),chooseSource);
    editor.append(sourceTools,importFile,importLabel,source,explanation);
    const aside = element('div','market-publish-aside');
    const details = element('section','market-publish-section');
    details.append(element('h2','',t('作品信息','Work information')),meta,field(t('简介（可选）','Summary (optional)'),summary));
    const image = element('section','market-publish-section');
    image.append(element('h2','',t('预览图','Preview image')),thumb,
      field(t('上传图片（可选）','Upload an image (optional)'),imageFile),removeImage);
    aside.append(details,image);
    layout.append(editor,aside);
    const actions = element('div','market-account-actions market-publish-actions');
    actions.append(paragraph('通过审核后，作品会出现在市场。','Your work appears in the market after approval.'),save);
    const footer = element('div','market-publish-footer');
    footer.append(message,actions);
    form.append(layout,footer);
    form.addEventListener('submit',async event => {
      event.preventDefault();
      updateDraft();
      let pkg;
      try { pkg = encodePackage(values.module,values.source.trim()); }
      catch (error) { status(error.message,true); return; }
      save.disabled = true;
      status();
      try {
        await request('/submissions',{name:values.name.trim(),summary:values.summary.trim(),authorName:values.authorName.trim(),
          contentRating:values.contentRating,package:pkg,
          ...(values.previewImage ? {previewImage:values.previewImage} : {}),
          ...(values.workId ? {workId:values.workId} : {}),
          ...(values.replacesPendingVersion ? {replacesPendingVersion:values.replacesPendingVersion} : {})});
        if (generation === current) {
          draft = null;
          location.assign(marketURL('market-submissions.html',{submitted:'1'}));
        }
      } catch (error) {
        if (generation === current) handleAccountError(error);
      } finally { save.disabled = false; }
    });
    node.append(form);
  }

  addEventListener('pagehide',() => { generation++; stopPair(); });
  addEventListener('pageshow',event => { if (event.persisted) void bootstrap(); });
  addEventListener('soulo:langchange',() => { if (ready) renderPage(); });

  async function bootstrap() {
    const current = ++generation;
    const [settings, session] = await Promise.allSettled([request('/config'),request('/session')]);
    if (current !== generation) return;
    appleEnabled = settings.status === 'fulfilled' && settings.value.appleEnabled;
    account = session.status === 'fulfilled' ? session.value : null;
    ready = true;
    renderPage();
  }
  void bootstrap();
})();
