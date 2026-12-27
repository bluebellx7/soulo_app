// Embedded in Soulo home HTML. Template links stay separate from the app's Quick Links.
function createShortcutGrid(t) {
  const editable = typeof Soulo.setTemplateState === 'function';
  const saved = Soulo.getTemplateState?.();
  let custom = Array.isArray(saved?.custom) ? saved.custom : [];
  let order = Array.isArray(saved?.order) ? saved.order : [];
  let items = [], gesture, tools, editor, dismissPicker;
  const element = (tag, kind, label) => {
    const node = document.createElement(tag);
    if (kind) node.className = kind;
    if (label) node.textContent = label;
    return node;
  };
  const button = (name, kind, action) => {
    const el = element('button', kind, name);
    el.type = 'button';
    el.addEventListener('click', action);
    return el;
  };
  const css = element('style');
  css.textContent = `
    .fav-tile { -webkit-user-drag:none; -webkit-touch-callout:none; }
    .fav-tile > * { pointer-events:none }
    button.fav-tile, [data-soulo-link-manager] { padding:0; background:none; border:0; }
    .fav-tile .link-letter { font-size:15px; font-weight:600; background:var(--tint); }
    .fav-tile.link-add .fav-icon-box { font-size:22px; font-weight:400; line-height:1; }
    html.soulo-wrap-quick-links #bookmarks-list.fav-scroll, body.managing-links #bookmarks-list.fav-scroll {
      max-height:34dvh; overflow:auto; display:grid; grid-template-columns:repeat(auto-fill,minmax(44px,1fr));
      align-items:start; gap:16px 10px; justify-items:center;
    }
    body.managing-links #details { display:grid !important }
    body.managing-links #favorites-panel { display:block !important }
    body.managing-links #bookmarks-list { padding-block:9px 2px }
    .link-tools, .link-head { display:flex; align-items:center; justify-content:space-between; gap:8px; min-height:44px }
    .link-tools { margin-bottom:6px; padding-inline:4px }
    :is(.link-tools,.link-head) h2 { flex:1; min-width:0; margin:0; font-size:15px; line-height:1.3; font-weight:600 }
    :is(.link-tools,.link-head) .cfg-done { min-height:34px; max-width:44%; overflow-wrap:anywhere }
    .managing-links .fav-tile[data-key]:not(.link-float) { position:relative }
    .link-badge { position:absolute; top:-6px; right:1px; width:16px; height:16px; padding:3px;
      border-radius:50%; background:var(--sheet); box-shadow:0 0 0 1px var(--edge) }
    .link-badge img.tool-icon { width:100%; height:100%; display:block }
    .managing-links .fav-label { color:var(--subtle-ink) }
    .fav-tile.link-slot { opacity:.22 }
    .fav-tile.link-float { position:fixed; z-index:1100; top:0; left:0; pointer-events:none;
      filter:drop-shadow(0 4px 7px #0005); opacity:1; will-change:transform }
    .link-float .fav-icon-box { background:var(--sheet); box-shadow:0 0 0 1px var(--edge) }
    #cfg-modal [data-soulo-link-manager] { padding:12px 14px; width:100%; color:var(--ink); }
    [data-soulo-link-manager]::after { content:'›'; color:var(--subtle-ink); font-size:18px; }
    body.editing-link { min-height:calc(var(--link-viewport,100dvh) + var(--link-top,0px));
      padding-block:calc(env(safe-area-inset-top) + 12px + var(--link-top,0px)) 16px }
    .editing-link main.start > [data-soulo-surface], .editing-link #bottom-menu,
    .editing-link #recent-panel, .editing-link .link-tools { display:none !important }
    /* Older hosts hide this entire row when any keyboard appears, including ours. */
    .editing-link #details { margin-top:0; visibility:visible !important }
    body.editing-link #bookmarks-list.fav-scroll { max-height:clamp(64px, calc(var(--link-viewport,100dvh) - 330px), 25dvh) }
    .editing-link .fav-tile:not(.link-selected) { opacity:.5 }
    .fav-tile.link-selected .fav-icon-box { box-shadow:0 0 0 2px var(--accent) }
    dialog.link-picker { box-sizing:border-box; position:fixed; inset:auto; outline:none; margin:0; width:min(244px,calc(100% - 24px));
      max-height:calc(100dvh - 24px); overflow:auto; overscroll-behavior:contain; padding:4px 0;
      border:1px solid var(--edge); border-radius:16px; background:var(--sheet); color:var(--ink);
      box-shadow:0 8px 30px #0004; }
    dialog.link-picker::backdrop { background:rgba(0,0,0,.12) }
    .link-picker button { display:flex; align-items:center; justify-content:space-between; gap:12px;
      padding:10px 16px; width:100%; min-height:48px; border:0; background:none; text-align:start; font-size:15px }
    .link-picker button + button { border-top:1px solid var(--edge) }
    .link-picker button:active { background:var(--card) }
    .link-picker button:focus-visible { text-decoration:none; background:var(--card) }
    .link-picker .tool-icon { flex:none; width:18px; height:18px }
    .link-editor { display:grid; grid-template-columns:minmax(0,1fr); gap:10px; margin-top:15px }
    .link-editor .cfg-card { background:var(--sheet) }
    dialog.link-editor { position:fixed; inset:auto 0; margin:0 auto; padding:12px 16px 18px;
      top:calc(var(--link-top,0px) + var(--link-viewport,100dvh) / 2);
      transform:translateY(-50%); width:min(380px,calc(100% - 32px));
      max-height:calc(var(--link-viewport,100dvh) - 24px); overflow:auto; overscroll-behavior:contain;
      color:var(--ink); background:var(--sheet); border:1px solid var(--edge);
      border-radius:22px; box-shadow:0 18px 55px #0004; text-align:start }
    dialog.link-editor:not([open]) { display:none }
    dialog.link-editor::backdrop { background:rgba(0,0,0,.42) }
    dialog.link-editor .cfg-card { background:var(--card) }
    dialog.link-editor .link-head { display:grid; grid-template-columns:1fr auto 1fr }
    dialog.link-editor .link-cancel { justify-self:start; min-width:48px; max-width:100% }
    dialog.link-editor .cfg-done { justify-self:end; min-height:44px; max-width:100% }
    dialog.link-editor .link-head h2 { font-size:16px; overflow-wrap:anywhere }
    dialog.link-editor .link-alert { overflow-wrap:anywhere }
    .link-editor input { display:block; width:100%; font-size:16px; padding:13px; border-radius:0; }
    .link-editor input + input { border-top:1px solid var(--edge); }
    .link-editor .cfg-card:focus-within { border-color:var(--accent) }
    .link-editor .link-actions { display:flex; gap:12px; flex-wrap:wrap; align-items:center; }
    .link-actions button, .link-head .link-cancel { border:0; background:none; min-height:44px; font-size:14px; padding:0; }
    .link-head .link-cancel { max-width:33%; overflow-wrap:anywhere }
    .link-head:has(.link-cancel) h2 { text-align:center }
    .link-actions button { min-width:44px; border-radius:11px; background:var(--card); }
    .link-actions button:disabled { opacity:.32 }
    .link-actions .link-remove { margin-inline-start:auto; background:none; padding:0 6px; }
    .link-alert, .link-remove { font-size:14px; color:#ff807b; }
    @media (prefers-color-scheme:light) { .link-alert, .link-remove { color:#bc2828 } }
    .link-alert:empty { display:none }
    .link-toast { position:fixed; z-index:1200; left:50%; bottom:18%; transform:translateX(-50%);
      padding:10px 18px; background:var(--sheet); border-radius:16px; }
  `;
  document.head.append(css);

  function address(value) {
    const raw = String(value || '').trim();
    if (!raw || raw.length > 4096 || /[\u0000-\u001f\\]/.test(raw)) return;
    try {
      const url = new URL(/^[a-z][\w+.-]*:/i.test(raw) ? raw : 'https://' + raw);
      if (/^https?:$/.test(url.protocol) && url.hostname && !url.username && !url.password &&
          url.href.length <= 4096) return url;
    } catch {}
  }
  function merged(ctx) {
    // Retain only bookmark IDs in the ordering. A removed favorite must disappear.
    const rows = new Map(), seen = new Set();
    for (const [list, local] of [[custom, true], [ctx.bookmarks || [], false]]) {
      for (const link of list) {
        const url = address(link?.url);
        if (!url || seen.has(url.href)) continue;
        const id = link.id || url.href;
        if (rows.has(id)) continue;
        seen.add(url.href);
        rows.set(id, {...link, id, local});
      }
    }
    const result = [];
    for (const id of order) {
      if (rows.has(id)) { result.push(rows.get(id)); rows.delete(id); }
    }
    return result.concat([...rows.values()]);
  }
  function failure() {
    const alert = editor?.querySelector('.link-alert');
    if (alert) { alert.textContent = t.failed; return; }
    const toast = element('div', 'link-toast', t.failed);
    toast.setAttribute('role', 'alert');
    document.body.append(toast);
    setTimeout(() => toast.remove(), 2800);
  }
  function persist(links, ids) {
    if (!editable || !Soulo.setTemplateState({custom:links, order:ids})) { failure(); return false; }
    custom = links;
    order = ids;
    render(Soulo.getContext());
    return true;
  }
  function tile(link) {
    const el = element(tools ? 'button' : 'a', 'fav-tile');
    el.dataset.key = link.id;
    el.draggable = false;
    if (link.local) { el.dataset.local = '1'; el.dataset.editLabel = t.edit; }
    if (tools) {
      const badge = element('span','link-badge');
      const image = element('img','tool-icon');
      image.src = Soulo.icon(link.local ? 'pencil' : 'bookmark.fill');
      image.alt = '';
      badge.append(image);
      el.append(badge);
      el.type = 'button';
      el.onclick = () => edit(link);
    } else el.href = link.url;
    const icon = element('span', 'fav-icon-box');
    const fallback = () => {
      icon.classList.add('link-letter');
      icon.textContent = Array.from(link.title || address(link.url).hostname)[0].toUpperCase();
    };
    if (link.favicon) {
      const image = element('img', 'favicon');
      image.alt = '';
      image.loading = 'lazy';
      image.decoding = 'async';
      image.draggable = false;
      image.onerror = fallback;
      image.src = link.favicon;
      icon.append(image);
    } else fallback();
    el.append(icon, element('span', 'fav-label', link.title));
    el.setAttribute('aria-label', link.title);
    return el;
  }
  function chooseDestination(event) {
    if (editor || dismissPicker) return;
    const ctx = Soulo.getContext();
    if (!ctx.actions?.includes('quickLinks') || typeof Soulo.perform !== 'function') {
      edit(null);
      return;
    }
    const anchor = event.currentTarget.getBoundingClientRect();
    const menu = element('dialog', 'link-picker');
    menu.autofocus = true;
    menu.setAttribute('role', 'dialog');
    menu.setAttribute('aria-label', t.add);
    function dismiss() {
      menu.close();
      menu.remove();
      dismissPicker = null;
    }
    function option(label, kind, symbol, action) {
      const choice = button(label, kind, () => {
        if (dismissPicker !== dismiss) return;
        dismiss();
        action();
      });
      const icon = element('img', 'tool-icon');
      icon.src = Soulo.icon(symbol);
      icon.alt = '';
      choice.append(icon);
      menu.append(choice);
    }
    option(ctx.actionLabels?.quickLinks || t.manage, 'link-native', 'square.grid.2x2', () => Soulo.perform('quickLinks'));
    option(t.templateOnly, 'link-local', 'pencil', () => edit(null));
    menu.addEventListener('click', e => { if (e.target === menu) dismiss(); });
    menu.addEventListener('cancel', e => { e.preventDefault(); dismiss(); });
    document.body.append(menu);
    dismissPicker = dismiss;
    menu.showModal();
    const width = menu.offsetWidth, height = menu.offsetHeight;
    const below = anchor.bottom + 6;
    menu.style.left = Math.max(12, Math.min(anchor.left + (anchor.width - width) / 2, innerWidth - width - 12)) + 'px';
    menu.style.top = Math.max(12, below + height <= innerHeight - 12 ? below : anchor.top - height - 6) + 'px';
  }

  function render(ctx) {
    if (gesture) { gesture.refresh = true; return; }
    items = merged(ctx);
    const content = document.createDocumentFragment();
    for (const item of items) content.append(tile(item));
    if (editable) {
      const add = button('', 'fav-tile link-add', chooseDestination);
      add.setAttribute('aria-label', t.add);
      add.append(element('span', 'fav-icon-box', '+'), element('span', 'fav-label', t.plus));
      content.append(add);
    }
    bookmarksBox.replaceChildren(content);
    if (editor) scheduleFit();
  }

  // Both modes use the existing home grid. A hidden favorites row is revealed
  // by CSS only while managing, so even a context update cannot persist it.
  function manage() {
    if (!editable || tools || editor) return;
    cancel();
    if (!modal.classList.contains('hidden')) closeModal();
    tools = element('div', 'link-tools');
    tools.append(element('h2', '', t.manage), button(t.done, 'cfg-done', finishManaging));
    favPanel.prepend(tools);
    document.body.classList.add('managing-links');
    render(Soulo.getContext());
    tools.scrollIntoView({block:'nearest'});
  }
  function finishManaging() {
    cancel();
    tools.remove();
    tools = null;
    document.body.classList.remove('managing-links');
    renderLists();
  }
  let fitFrame = 0;
  function scheduleFit() {
    if (editor && !fitFrame) fitFrame = requestAnimationFrame(fit);
  }
  function fit() {
    fitFrame = 0;
    if (!editor || !window.visualViewport) return;
    if (editor.open) {
      editor.style.setProperty('--link-top', visualViewport.offsetTop + 'px');
      editor.style.setProperty('--link-viewport', visualViewport.height + 'px');
      return;
    }
    // WebKit can pan the visual viewport as well as shrink it on focus.
    const top = Math.max(0, Math.min(visualViewport.pageTop, innerHeight - visualViewport.height));
    document.body.style.setProperty('--link-top', top + 'px');
    document.body.style.setProperty('--link-viewport', visualViewport.height + 'px');
    selectTile();
  }
  function selectTile() {
    const selected = Array.from(bookmarksBox.children).find(el => (el.dataset.key || '') === editor.dataset.key);
    if (!selected) return;
    selected.classList.add('link-selected');
    if (bookmarksBox.scrollHeight <= bookmarksBox.clientHeight && bookmarksBox.scrollWidth <= bookmarksBox.clientWidth) return;
    const box = bookmarksBox.getBoundingClientRect(), rect = selected.getBoundingClientRect();
    const dy = Math.min(0, rect.top - box.top) + Math.max(0, rect.bottom - box.bottom);
    const dx = Math.min(0, rect.left - box.left) + Math.max(0, rect.right - box.right);
    if (Math.abs(dx) >= 1 || Math.abs(dy) >= 1) bookmarksBox.scrollBy(dx, dy);
  }
  function back() {
    cancelAnimationFrame(fitFrame);
    fitFrame = 0;
    if (editor.open) editor.close();
    editor.remove();
    editor = null;
    bookmarksBox.inert = false;
    bookmarksBox.querySelector('.link-selected')?.classList.remove('link-selected');
    document.body.classList.remove('editing-link');
    document.body.style.removeProperty('--link-viewport');
    document.body.style.removeProperty('--link-top');
    modalOpen = false;
    syncChrome();
  }
  function edit(link) {
    if (!editable || editor) return;
    cancel();
    const pinned = link && !link.local;
    const label = pinned ? t.pinned : link ? t.edit : t.add;
    const body = editor = element(link ? 'section' : 'dialog', 'link-editor');
    body.dataset.key = link?.id || '';
    body.setAttribute('aria-label', label);
    const head = element('div', 'link-head');
    head.append(element('h2', '', label), button(pinned ? t.done : t.save, 'cfg-done', pinned ? back : save));
    body.append(head);
    // Keep the add dialog outside the row hidden by the 1.2.37 keyboard.
    if (link) {
      favPanel.append(body);
      bookmarksBox.inert = true;
      document.body.classList.add('editing-link');
    } else {
      document.body.append(body);
      body.addEventListener('cancel', e => { e.preventDefault(); back(); });
    }
    modalOpen = true;
    syncChrome();
    const fields = element('div', 'cfg-card');
    const input = (label, value) => {
      const node = element('input');
      node.placeholder = label;
      node.setAttribute('aria-label', label);
      node.autocomplete = 'off';
      node.setAttribute('autocorrect', 'off');
      node.value = value || '';
      node.readOnly = !!pinned;
      fields.append(node);
      return node;
    };
    const title = input(t.title, link?.title);
    const url = input(t.url, link?.url);
    title.maxLength = 64;
    url.inputMode = 'url';
    url.autocapitalize = 'none';
    url.spellcheck = false;
    const error = element('div', 'link-alert');
    error.setAttribute('role','alert');
    body.append(fields, error);
    if (!pinned) {
      head.prepend(button(t.cancel, 'link-cancel', back));
      title.enterKeyHint = 'next';
      url.enterKeyHint = 'done';
      title.onkeydown = e => {
        if (e.key !== 'Enter' || e.isComposing) return;
        e.preventDefault();
        url.focus();
      };
      url.onkeydown = e => {
        if (e.key !== 'Enter' || e.isComposing) return;
        e.preventDefault();
        save();
      };
      url.oninput = () => { error.textContent = ''; };
    }
    const ids = () => items.map(i => i.id);
    function save() {
      const parsed = address(url.value);
      if (!parsed) { error.textContent = t.invalid; url.focus(); return; }
      const match = items.find(i => i.id !== link?.id && address(i.url)?.href === parsed.href);
      if (match) { error.textContent = t.failed + ' · ' + match.title; url.focus(); return; }
      const id = link?.id || crypto.getRandomValues(new Uint32Array(4)).join('-');
      const next = {id, title:title.value.trim() || parsed.hostname, url:parsed.href, local:true};
      const links = link ? custom.map(i => i.id === id ? next : i) : custom.concat(next);
      if (persist(links, link ? ids() : ids().concat(id))) {
        back();
        if (!link) bookmarksBox.querySelector('.link-add')?.scrollIntoView({block:'nearest', inline:'nearest'});
      }
    }
    scheduleFit();
    if (!link) {
      // Open and focus synchronously within the tap that authorizes the iOS keyboard.
      title.autofocus = true;
      body.showModal();
      title.focus({preventScroll:true});
      return;
    }
    const actions = element('div', 'link-actions');
    const move = (delta, label) => {
      const control = button(delta < 0 ? '←' : '→', '', () => {
        const sorted = ids(), from = sorted.indexOf(link.id);
        if (from < 0 || !sorted[from + delta]) return;
        sorted.splice(from,1);
        sorted.splice(from + delta,0,link.id);
        if (persist(custom, sorted)) back();
      });
      control.setAttribute('aria-label',label);
      control.disabled = !items[ids().indexOf(link.id) + delta];
      actions.append(control);
    };
    move(-1,t.up);
    move(1,t.down);
    if (!pinned) {
      let confirming = false;
      const remove = button(t.delete, 'link-remove', () => {
        if (!confirming) { confirming = true; remove.textContent = t.confirm; return; }
        if (persist(custom.filter(i => i.id !== link.id), ids().filter(id => id !== link.id))) back();
      });
      actions.append(remove);
    }
    body.append(actions);
  }

  // Until the hold starts, WebKit owns the pan. While dragging, move only
  // a lightweight copy, reserving the original tile's slot in the grid.
  function release(g) {
    gesture = null;
    clearTimeout(g.timer);
    cancelAnimationFrame(g.frame);
    g.copy?.remove();
    g.tile.classList.remove('link-slot');
  }
  function cancel() {
    const g = gesture;
    if (!g) return;
    release(g);
    if (g.moved || g.refresh) render(Soulo.getContext());
  }
  function place(g) {
    g.frame = 0;
    const grid = g.grid, bounds = grid.getBoundingClientRect();
    const x = g.x - g.dx, y = g.y - g.dy;
    g.copy.style.transform = 'translate3d(' + x + 'px,' + y + 'px,0) scale(1.13)';
    if (!g.moved) return;
    const scroll = (n, min, max) => n < min+22 ? -7 : n > max-22 ? 7 : 0;
    const left = grid.scrollLeft, top = grid.scrollTop;
    if (grid.scrollWidth > grid.clientWidth) grid.scrollLeft += scroll(g.x, bounds.left, bounds.right);
    if (grid.scrollHeight > grid.clientHeight) grid.scrollTop += scroll(g.y, bounds.top, bounds.bottom);
    if (grid.scrollLeft !== left || grid.scrollTop !== top) g.frame = requestAnimationFrame(() => place(g));
    const tiles = [...grid.querySelectorAll('[data-key]')];
    const rects = tiles.map(el => el.getBoundingClientRect());
    let best = Infinity, at = -1;
    rects.forEach((rect,i) => {
      const distance = Math.hypot(x + g.width/2 - rect.left - rect.width/2, y + g.height/2 - rect.top - rect.height/2);
      if (distance < best) { at = i; best = distance; }
    });
    const from = tiles.indexOf(g.tile);
    if (from === at || from < 0 || at < 0) return;
    const anchor = tiles[at];
    grid.insertBefore(g.tile, from < at ? anchor.nextSibling : anchor);
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
      for (let i=Math.min(from,at); i<=Math.max(from,at); i++) {
        const el = tiles[i];
        if (el === g.tile) continue;
        const to = el.getBoundingClientRect();
        el.animate([{transform:'translate('+(rects[i].left-to.left)+'px,'+(rects[i].top-to.top)+'px)'}, {transform:'none'}],
                   {duration:145, easing:'ease-out'});
      }
    }
  }
  function begin(grid, target, point) {
    cancel();
    if (editor) return;
    const tile = target.closest(tools ? '[data-key]' : '[data-key], .link-add');
    if (!tile) return;
    const g = gesture = {grid, tile, startX:point.clientX, startY:point.clientY, x:point.clientX, y:point.clientY};
    g.timer = setTimeout(() => {
      if (g !== gesture || !tile.isConnected) return;
      if (tile.classList.contains('link-add')) { g.manage = true; return; }
      g.held = true;
    }, tools ? 180 : 350);
  }
  function startDrag(g) {
    document.dispatchEvent(new Event('soulo:link-drag'));
    const rect = g.tile.getBoundingClientRect();
    g.width = rect.width;
    g.height = rect.height;
    g.dx = g.startX - rect.left;
    g.dy = g.startY - rect.top;
    g.copy = g.tile.cloneNode(true);
    g.copy.setAttribute('aria-hidden', 'true');
    g.copy.removeAttribute('href');
    g.copy.classList.add('link-float');
    document.body.append(g.copy);
    g.tile.classList.add('link-slot');
    g.tile.dataset.souloHeldItem = '';
    g.moved = true;
  }
  function move(e, p) {
    const g = gesture;
    if (!g) return;
    const distance = Math.hypot(p.clientX-g.startX,p.clientY-g.startY);
    if (!g.held) { if (distance > 10) cancel(); return; }
    if (e.cancelable) e.preventDefault();
    if (!g.copy && distance <= 10) return;
    if (!g.copy) startDrag(g);
    g.x = p.clientX; g.y = p.clientY;
    if (!g.frame) g.frame = requestAnimationFrame(() => place(g));
  }
  function finish(e) {
    const g = gesture;
    if (!g) return;
    if (g.manage) {
      if (e.cancelable) e.preventDefault();
      release(g);
      manage();
      return;
    }
    if (!g.held) { cancel(); return; }
    if (e.cancelable) e.preventDefault();
    if (g.frame) { cancelAnimationFrame(g.frame); place(g); }
    release(g);
    if (g.moved) {
      const ids = Array.from(g.grid.querySelectorAll('[data-key]'), el => el.dataset.key);
      if (!persist(custom, ids)) render(Soulo.getContext());
    } else {
      const link = items.find(i => i.id === g.tile.dataset.key);
      if (link && (tools || (link.local && !g.tile.hasAttribute('data-soulo-held-item')))) edit(link);
      if (g.refresh) render(Soulo.getContext());
    }
  }
  function gestures(grid) {
    grid.addEventListener('touchstart', e => {
      if (e.touches.length === 1) begin(grid, e.target, e.touches[0]); else cancel();
    }, {passive:true});
    grid.addEventListener('touchmove', e => {
      if (e.touches.length !== 1) cancel(); else move(e, e.touches[0]);
    }, {passive:false});
    grid.addEventListener('touchend', finish, {passive:false});
    grid.addEventListener('touchcancel', cancel);
    grid.addEventListener('pointerdown', e => {
      const tile = e.target.closest('[data-key], .link-add');
      if (tile) delete tile.dataset.souloHeldItem;
      if (tile && e.pointerType !== 'touch' && e.button === 0) {
        tile.setPointerCapture(e.pointerId);
        begin(grid, e.target, e);
      }
    });
    grid.addEventListener('pointermove', e => { if (e.pointerType !== 'touch') move(e,e); });
    grid.addEventListener('pointerup', e => { if (e.pointerType !== 'touch') finish(e); });
    grid.addEventListener('pointercancel', e => { if (e.pointerType !== 'touch') cancel(); });
    grid.addEventListener('contextmenu', e => {
      const tile = e.target.closest('[data-local]');
      if (tile) {
        e.preventDefault();
        if (!gesture && tools) edit(items.find(i => i.id === tile.dataset.key));
      }
    });
    grid.addEventListener('scroll', () => { if (!gesture?.held) cancel(); }, {passive:true});
  }
  if (editable) {
    gestures(bookmarksBox);
    const link = button(t.manage,'cfg-toggle-row',manage);
    link.setAttribute('aria-label', t.manage);
    link.dataset.souloLinkManager = '';
    modal.querySelector('.cfg-card')?.append(link);
    document.addEventListener('soulo:manage-links',manage);
    document.addEventListener('soulo:edit-link', e => {
      const link = items.find(i => i.local && i.id === e.detail);
      if (link) edit(link);
    });
    document.addEventListener('soulo:template-save-failed',failure);
    const interrupt = () => { cancel(); dismissPicker?.(); };
    document.addEventListener('visibilitychange',interrupt);
    window.addEventListener('blur',cancel);
    window.addEventListener('resize',interrupt);
    window.visualViewport?.addEventListener('resize',scheduleFit);
    window.visualViewport?.addEventListener('scroll',scheduleFit);
    document.addEventListener('soulo:contextchange', () => {
      if (tools && !cfg.showFavorites) render(Soulo.getContext());
    });
    document.addEventListener('soulo:home-layout', e => {
      if (editor || tools || dismissPicker) e.stopImmediatePropagation();
    }, true);
    window.addEventListener('keydown', e => {
      if (e.key !== 'Escape' || dismissPicker) return;
      if (editor) back();
      else if (tools) finishManaging();
    });
  }
  return render;
}
