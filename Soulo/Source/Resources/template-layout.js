(() => {
  const metadata = document.querySelector('meta[name="soulo-template-layout"]');
  if (!metadata || document.querySelector('#cfg-modal #bottom-slots')) return;
  let configuration;
  try {
    const bytes = Uint8Array.from(atob(metadata.content), value => value.charCodeAt(0));
    configuration = JSON.parse(new TextDecoder().decode(bytes));
  } catch { return; }

  const { labels, theme } = configuration;
  const main = document.querySelector('main,[role="main"]') || document.body;
  const send = (operation, value) => window.webkit?.messageHandlers?.souloCustomization?.postMessage([operation, value]);
  const words = key => labels['option_' + key];
  const make = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text) node.textContent = text;
    if (tag === 'button') node.type = 'button';
    return node;
  };
  if (configuration.legacyTabs && !main.querySelector('[data-soulo-action="tabs"]')) {
    const bar = main.querySelector(configuration.legacyTabs);
    if (bar) {
      const tabs = document.createElement('button');
      tabs.type = 'button';
      tabs.dataset.souloAction = 'tabs';
      tabs.className = 'soulo-layout-legacy-tabs';
      const label = document.createElement('span');
      label.textContent = configuration.actionLabels.tabs;
      if (configuration.id === 'command-line') {
        const key = document.createElement('span');
        key.className = 'key-tag';
        key.textContent = '/t';
        tabs.append(label, key);
      } else {
        const icon = document.createElement('img');
        icon.src = 'soulo-asset://symbol/square.on.square';
        icon.alt = '';
        tabs.append(icon, label);
      }
      if (configuration.id === 'daily-index') {
        const mast = bar.closest('.mast');
        if (mast) mast.before(bar);
        bar.append(tabs);
      } else {
        bar.insertBefore(tabs, bar.querySelector('[data-soulo-action="settings"]'));
      }
      bar.dataset.souloLegacyBar = configuration.id;
      tabs.addEventListener('click', event => { if (event.isTrusted) send('layoutAction', 'tabs'); });
    }
  }
  const readingRoom = configuration.id === 'reading-room';
  const shortcutOptions = new Map((configuration.shortcuts || []).map(item => [item.id, item]));
  let shortcutBar = shortcutOptions.size
    ? main.querySelector('[data-soulo-shortcuts]') || (configuration.shortcutBar && main.querySelector(configuration.shortcutBar))
    : null;
  if (!shortcutBar && configuration.shortcutAnchor) {
    shortcutBar = make('nav', 'sl-added-toolbar');
    shortcutBar.setAttribute('aria-label', words('shortcuts'));
    const anchor = main.querySelector(configuration.shortcutAnchor);
    if (anchor) anchor.after(shortcutBar);
    else main.append(shortcutBar);
  }
  const shortcutButtons = new Map();
  if (shortcutBar) {
    shortcutBar.dataset.layoutShortcuts = configuration.id;
    for (const button of shortcutBar.querySelectorAll('button[data-soulo-action]')) {
      if (!shortcutOptions.has(button.dataset.souloAction) || shortcutButtons.has(button.dataset.souloAction)) continue;
      shortcutButtons.set(button.dataset.souloAction, button);
      const label = button.querySelector(':scope > span:not(.key-tag,.tool-badge,.dock-icon)');
      label?.classList.add('sl-dock-label');
    }
  }
  const defaultShortcuts = Array.from(shortcutButtons.keys()).slice(0, configuration.shortcutLimit);
  const dockHasIcons = Array.from(shortcutButtons.values()).some(button => button.querySelector('img,svg'))
    || defaultShortcuts.length === 0;
  const catalogCollections = new Set(['favorites', 'recent']);
  const supplemental = new Set();
  for (const { id, selector, label } of configuration.sections) {
    if (!catalogCollections.has(id) || main.querySelector(selector)) continue;
    const readingRecents = readingRoom && id === 'recent';
    const section = make('section', readingRecents ? 'sections sl-reading-recents' : 'sl-library');
    const header = make('div', readingRecents ? 'shelf-head' : 'sl-library-heading');
    const title = make('h2', '', label);
    title.id = 'sl-library-' + id;
    section.dataset.slCollection = id;
    section.setAttribute('aria-labelledby', title.id);
    header.append(title);
    section.append(header, make('ul', readingRecents ? 'list' : 'sl-library-list'));
    const shelf = readingRecents && main.querySelector('#shelf')?.closest('.sections');
    if (shelf) shelf.after(section);
    else main.append(section);
    if (!readingRecents) supplemental.add(id);
  }
  const authored = Array.from(main.querySelectorAll('[data-soulo-layout-section]')).slice(0, 24);
  const generic = authored.length ? authored : Array.from(main.children).filter(node =>
    node.matches('header,nav,section,article,aside,footer,form,div,ul,ol') && !node.hidden &&
    (node.childElementCount > 0 || node.textContent.trim())
  ).slice(0, 12);
  const entries = configuration.sections.map(section => ({
    ...section,
    node: main.querySelector(section.selector)
  })).filter(section => section.node);
  if (!entries.length) {
    const ids = new Set();
    for (const [index, node] of generic.entries()) {
      const key = node.getAttribute('data-soulo-layout-section') || node.id;
      const id = /^[a-z0-9-]{1,40}$/.test(key) && !ids.has(key) ? key : 'block-' + index;
      if (ids.has(id)) continue;
      ids.add(id);
      const label = node.getAttribute('data-soulo-layout-label') || node.getAttribute('aria-label') ||
        node.querySelector('h1,h2,h3,legend')?.textContent.trim() ||
        labels[node.localName] || labels.section.replace('%@', String(index + 1));
      entries.push({ id, label: label.slice(0, 88), node, required: false });
    }
  }
  if (!entries.length && !shortcutBar) return;

  const individual = new Map();
  const individualNodes = new Map();
  const sectionNodes = new Map(entries.map(entry => [entry.node, entry.id]));
  const entryNames = {
    engines: 'searchOptions', 'open-scopes': 'searchOptions', voice: 'voice',
    go: 'submit', 'submit-btn': 'submit', 'submit-search': 'submit', 'search-submit': 'submit',
    prev: 'previous', next: 'next', 'jump-today': 'today', 'weather-button': 'weather',
    'clear-filter': 'filter', 'clear-done': 'clear', 'clear-btn': 'clear', 'memo-clear': 'clear',
    'add-btn': 'add', add: 'add', 'task-submit': 'add', 'clock-toggle': 'contrast',
    'open-search': 'searchOptions', 'open-tasks': 'tasks', 'dim-toggle': 'contrast',
    toggle: 'timer', reset: 'clear'
  };
  let indexedControls = false;
  const indexControls = () => {
    if (indexedControls) return;
    indexedControls = true;
    const controls = document.querySelectorAll(
      '[data-soulo-action],[data-soulo-layout-entry],button[id],button[data-min],button[data-color],[role="button"][id]'
    );
    for (const node of controls) {
      if (shortcutBar && shortcutBar.contains(node) && shortcutOptions.has(node.dataset.souloAction)) continue;
      const action = node.dataset.souloAction;
      const identity = node.dataset.souloLayoutEntry || node.id || node.dataset.min || node.dataset.color;
      const id = action ? 'action-' + action : 'control-' + identity;
      const name = action ? configuration.actionLabels[action] : words(entryNames[identity] || '');
      const label = (action ? name : node.getAttribute('aria-label')) || name || node.textContent.trim();
      if (!label || !/^[a-zA-Z0-9_-]{1,64}$/.test(id)) continue;
      if (!individual.has(id)) {
        if (individual.size === 96) continue;
        individual.set(id, { id, label: label.slice(0, 88), search: Boolean(node.closest('form[role=search],form[data-soulo-search-controls]')) });
      }
      individualNodes.set(node, id);
    }
  };

  const documentOrder = (a, b) => a.node.compareDocumentPosition(b.node) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1;
  const groups = new Map();
  for (const entry of entries) {
    const parent = entry.node.parentElement;
    if (!groups.has(parent)) groups.set(parent, []);
    groups.get(parent).push(entry);
  }
  for (const group of groups.values()) group.sort(documentOrder);

  let state = configuration.state;
  const hidden = new Set(state.hidden);
  const hiddenEntries = new Set(state.hiddenEntries || []);
  const shownCollections = new Set(state.shownCollections || []);
  const applyDefaults = () => {
    if (!configuration.homeDefaults) return;
    if (readingRoom) state.readingRoomShowsRecents = false;
    for (const {id, node} of entries) {
      if (!supplemental.has(id) && (id === 'recent' || node.id === 'recent-panel')) hidden.add(id);
    }
  };
  if (!configuration.hasSavedLayout) applyDefaults();
  if (hiddenEntries.size) indexControls();
  const shortcutSection = entries.find(entry => entry.node === shortcutBar);
  const shortcuts = () => state.shortcutActions ?? state.readingRoomShortcuts ??
    (hidden.has(shortcutSection?.id) ? [] : defaultShortcuts.filter(id => !hiddenEntries.has('action-' + id)));
  const titleNode = main.querySelector('[data-soulo-editable-title], h1');
  const originalTitle = titleNode?.textContent;
  let replacedTitle = false;
  const ordered = group => {
    const rank = entry => {
      const index = state.order.indexOf(entry.id);
      return index < 0 ? state.order.length + group.indexOf(entry) : index;
    };
    return group.slice().sort((first, second) => rank(first) - rank(second));
  };

  const css = document.createElement('style');
  css.textContent = `
    [data-soulo-layout-hidden] { display: none !important; }
    [data-soulo-legacy-bar="daily-index"] { flex-wrap: wrap; border-top: 1px solid var(--rule-strong); }
    [data-soulo-legacy-bar="daily-index"] .soulo-layout-legacy-tabs {
      display: inline-flex; align-items: center; gap: 5px; min-height: 44px; border: 0;
      background: transparent; color: var(--accent); padding-inline: 6px; font-weight: 650;
    }
    [data-soulo-legacy-bar="daily-index"] img { width: 14px; height: 14px; }
    [data-soulo-legacy-bar="command-line"] { grid-template-columns: repeat(2, minmax(0,1fr)); }
    @media (min-width: 560px) {
      [data-soulo-legacy-bar="command-line"] { grid-template-columns: repeat(4, minmax(0,1fr)); }
    }
    [data-soulo-legacy-bar="today-list"] { justify-content: space-between; }
    html[data-catalog-layout], html[data-catalog-layout] body {
      inline-size: 100%; max-inline-size: 100%; overflow-x: clip;
    }
    html[data-catalog-layout] main { max-inline-size: 100%; min-inline-size: 0; }
    html[data-catalog-layout="reading-room"] body {
      padding-inline: max(16px, env(safe-area-inset-left)) max(16px, env(safe-area-inset-right));
    }
    html[data-catalog-layout="reading-room"] main { inline-size: 100%; max-inline-size: 620px; }
    html[data-catalog-layout="reading-room"] :is(.study-header, .sections, .search-slot, .study-tools) {
      min-inline-size: 0; max-inline-size: 100%;
    }
    html[data-catalog-layout="reading-room"] .sections { border-left: 1px solid var(--line); }
    html[data-catalog-layout="reading-room"]:not([data-reading-theme]) {
      --paper: #fbefe2; --sheet: #fdf7f0; --forest: #78512f; --forest-deep: #53391f;
      --brass: #efbd86; --ink: #492f21; --muted: #826651; --accent: #895431; --line: #eed8c7;
    }
    html[data-catalog-layout="reading-room"]:not([data-reading-theme]) body {
      background: linear-gradient(180deg, #fdf6ef, var(--paper));
    }
    html[data-catalog-layout="reading-room"] :is(.study-tools button,.search button) { color: var(--brass); }
    html[data-catalog-layout="reading-room"] .list .initial {
      background: color-mix(in srgb, var(--accent) 12%, var(--sheet));
    }
    html[data-catalog-layout="reading-room"] .list li + li { border-color: var(--line); }
    main [data-layout-shortcuts] {
      display: grid; grid-template-columns: repeat(var(--sl-dock-columns), minmax(0, 1fr));
      min-inline-size: 0; max-inline-size: 100%;
    }
    main [data-layout-shortcuts] > button { min-inline-size: 0; min-block-size: 44px; }
    main [data-layout-shortcuts] > button img { flex: none; }
    @media (max-width: 360px) {
      body > [data-soulo-surface="toolbar"][data-soulo-shortcuts]:has(> button:nth-child(5)),
      body > [data-soulo-surface="toolbar"][data-soulo-shortcuts]:has(> button:nth-child(5)) > button {
        padding-inline: 1px;
      }
    }
    main [data-layout-shortcuts] .sl-dock-label {
      display: block; min-inline-size: 0; max-inline-size: 100%;
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
    }
    main .sl-added-toolbar {
      gap: 3px; margin-block: 10px; padding: 3px;
      color: var(--ink, inherit); border: 1px solid var(--edge, #90909044);
      background: var(--surface, var(--sheet, var(--glass, transparent))); border-radius: 13px;
    }
    main .sl-added-toolbar > button {
      display: grid; place-items: center; align-content: center; gap: 3px; padding: 4px 1px;
      background: none; border: 0; border-radius: 8px; color: inherit; font: 500 .78rem/1.25 system-ui, sans-serif;
    }
    main .sl-added-toolbar > button:active { background: color-mix(in srgb, currentColor 10%, transparent); }
    .sl-symbol {
      --sl-symbol-width: 16px;
      display: inline-block; flex: none; width: var(--sl-symbol-width); height: 16px;
    }
    .sl-library {
      min-width: 0; margin-block: 14px 0; padding: 12px 14px 6px;
      color: var(--sl-library-ink); background: var(--sl-library-surface);
      border-radius: var(--sl-library-radius, 14px);
      border: 1px solid color-mix(in srgb, currentColor 18%, transparent);
    }
    .sl-library-heading h2 { margin: 0; color: var(--sl-library-accent); font-size: .9rem; font-weight: 650; }
    .sl-library-list { list-style: none; margin: 3px 0 0; padding: 0; }
    .sl-library-list li + li { border-top: 1px solid color-mix(in srgb, currentColor 15%, transparent); }
    :is(a, button).sl-library-item {
      display: flex; gap: 9px; align-items: center; min-height: 44px; width: 100%; padding: 5px 0;
      white-space: normal; border: 0; background: transparent; color: inherit; text-align: start;
      font: inherit; font-size: .85rem; text-decoration: none;
    }
    .sl-library-item :is(.sl-library-name,.sl-library-host) {
      display: block; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    }
    .sl-library-item .sl-library-copy { flex: 1; min-width: 0; }
    .sl-library-item .sl-library-host, .sl-library-empty { font-size: .74rem; opacity: .76; }
    .sl-library-empty { padding: 12px 0; margin: 0; }
    .sl-library-badge {
      display: grid; place-items: center; flex: none; width: 27px; height: 27px; border-radius: 7px;
      background: color-mix(in srgb, var(--sl-library-accent) 13%, var(--sl-library-surface));
      color: var(--sl-library-accent); font-size: .76rem; font-weight: 650;
    }
    .sl-library-badge > img { width: 16px; height: 16px; border-radius: 3px; object-fit: contain; }
    html[data-catalog-layout="command-line"] .sl-library { font-family: inherit; }
    html[data-catalog-layout="tile-desk"] main:not(:has([data-pane]:not([data-soulo-layout-hidden]))) :is(.switch,#tiles) { display: none; }
    html[data-catalog-layout="today-list"] .sheet { border-left-width: 1px; border-left-color: var(--line); }
    html[data-catalog-layout="single-sheet"] .note::before { display: none; }
    html[data-catalog-layout="tidal-desk"] .dock-icon {
      background: color-mix(in srgb, var(--sea-glass) 12%, transparent);
      border-color: color-mix(in srgb, var(--sea-glass) 20%, transparent);
    }
    .study-tools[data-layout-shortcuts] { gap: 3px; }
    .study-tools[data-layout-shortcuts] button { padding: 6px 2px; }
    .study-tools[data-layout-shortcuts][data-dense] button { flex-direction: column; gap: 4px; }
    [data-layout-shortcuts="command-line"] .key-tag { flex: none; }
    [data-layout-shortcuts="command-line"][data-dense] .key-tag { display: none; }
    [data-layout-shortcuts="command-line"][data-dense] > button { justify-content: center; padding-inline: 2px; }
    .sl-reading-term {
      display: flex; align-items: center; gap: 11px; width: 100%; min-height: 48px;
      padding: 8px 0; color: inherit; background: none; border: 0; text-align: start;
    }
    .sl-reading-term .label { overflow-wrap: anywhere; }
    html[data-reading-theme] {
      --paper: color-mix(in srgb, var(--sl-reading-theme) 9%, #fbfaf3);
      --sheet: color-mix(in srgb, var(--sl-reading-theme) 4%, #fffdfa);
      --forest: color-mix(in srgb, var(--sl-reading-theme) 40%, #122921);
      --forest-deep: color-mix(in srgb, var(--sl-reading-theme) 24%, #10211b);
      --brass: color-mix(in srgb, var(--sl-reading-theme) 24%, #f1d7a0);
      --ink: color-mix(in srgb, var(--sl-reading-theme) 18%, #172320);
      --muted: color-mix(in srgb, var(--sl-reading-theme) 25%, #465551);
      --accent: color-mix(in srgb, var(--sl-reading-theme) 48%, #183227);
      --line: color-mix(in srgb, var(--sl-reading-theme) 16%, #eeeee8);
    }
    html[data-reading-theme] body {
      background: linear-gradient(180deg, var(--sheet), var(--paper)) !important;
    }
    html[data-reading-theme] .study-header {
      background: radial-gradient(ellipse at top right, color-mix(in srgb, var(--brass) 25%, transparent), transparent 61%),
        linear-gradient(145deg, var(--forest), var(--forest-deep));
    }
    html[data-reading-theme] .study-tools { border-color: color-mix(in srgb, var(--brass) 34%, transparent); }
    html[data-reading-theme] :is(.study-tools button, .search button) { color: var(--brass); }
    html[data-reading-theme] .list .initial { background: color-mix(in srgb, var(--sl-reading-theme) 14%, var(--sheet)); }
    html[data-reading-theme] .list li + li { border-color: var(--line); }
    html[data-reading-theme] .soulo-layout-dialog[data-template="reading-room"] {
      --layout-surface: var(--paper) !important;
      --layout-ink: var(--ink) !important;
      --layout-accent: var(--accent) !important;
    }
    html[data-template-theme] .sl-library {
      --sl-library-surface: var(--sl-tone-card); --sl-library-ink: var(--sl-tone-ink);
      --sl-library-accent: var(--sl-tone-accent);
    }
    html[data-catalog-layout="tidal-desk"][data-template-theme] {
      --tidal-cover-light: color-mix(in srgb, var(--soulo-theme-color) 30%, #20232d);
      --tidal-cover-deep: color-mix(in srgb, var(--soulo-theme-color) 14%, #141720);
      --tidal-cover-edge: color-mix(in srgb, var(--soulo-theme-color) 22%, #232532);
      --tidal-search: color-mix(in srgb, var(--tidal-cover-deep) 62%, transparent);
      --sunlight: color-mix(in srgb, var(--soulo-theme-color) 24%, #ffe1ae);
    }
    html[data-catalog-layout="tidal-desk"][data-template-theme] body {
      background: radial-gradient(ellipse at top right, var(--tidal-cover-light), transparent 56%), var(--bg);
    }
    html[data-catalog-layout="tidal-desk"][data-template-theme] .cover {
      background: linear-gradient(138deg, var(--tidal-cover-light), var(--tidal-cover-deep) 55%, var(--tidal-cover-edge));
    }
    html[data-catalog-layout="tidal-desk"][data-template-theme] .cover form {
      background: var(--tidal-search);
    }
    html[data-catalog-layout="tidal-desk"][data-template-theme] canvas.chart { mix-blend-mode: luminosity; }
    html[data-template-theme] {
      --sl-tone-page: color-mix(in srgb, var(--soulo-theme-color) 10%, #f9f7f1);
      --sl-tone-card: color-mix(in srgb, var(--soulo-theme-color) 5%, #fffdf9);
      --sl-tone-tint: color-mix(in srgb, var(--soulo-theme-color) 15%, var(--sl-tone-card));
      --sl-tone-ink: color-mix(in srgb, var(--soulo-theme-color) 13%, #182322);
      --sl-tone-muted: color-mix(in srgb, var(--soulo-theme-color) 18%, #4b5453);
      --sl-tone-accent: color-mix(in srgb, var(--soulo-theme-color) 48%, #24302a);
      --sl-tone-accent-deep: color-mix(in srgb, var(--soulo-theme-color) 35%, #242a28);
      --sl-tone-accent-bloom: color-mix(in srgb, var(--soulo-theme-color) 66%, #a7a09a);
      --sl-tone-line: color-mix(in srgb, var(--soulo-theme-color) 20%, #eeeae4);
      --sl-tone-glass: color-mix(in srgb, var(--sl-tone-card) 85%, transparent);
      --sl-wallpaper-glass: color-mix(in srgb, var(--sl-tone-accent-deep) 76%, transparent);
    }
    html:is([data-template-dark], [data-catalog-layout="color-study"][data-color="ink"])[data-template-theme] {
      --sl-tone-page: color-mix(in srgb, var(--soulo-theme-color) 9%, #10131b);
      --sl-tone-card: color-mix(in srgb, var(--soulo-theme-color) 15%, #1c212b);
      --sl-tone-ink: color-mix(in srgb, var(--soulo-theme-color) 10%, #ffffff);
      --sl-tone-muted: color-mix(in srgb, var(--soulo-theme-color) 16%, #c9d2da);
      --sl-tone-accent: color-mix(in srgb, var(--soulo-theme-color) 38%, #f9fbff);
      --sl-tone-line: color-mix(in srgb, var(--sl-tone-accent) 23%, transparent);
      --sl-tone-glass: color-mix(in srgb, var(--sl-tone-card) 73%, transparent);
    }
    html[data-catalog-layout="color-study"][data-color="grove"][data-template-theme] {
      --sl-tone-page: color-mix(in srgb, var(--soulo-theme-color) 14%, #e9efe6);
      --sl-tone-card: color-mix(in srgb, var(--soulo-theme-color) 8%, #f5faf1);
    }
    html[data-catalog-layout="color-study"][data-template-theme] {
      --sl-color-rose-light: color-mix(in srgb, var(--soulo-theme-color) 55%, #d594a2);
      --sl-color-rose-deep: color-mix(in srgb, var(--soulo-theme-color) 52%, #854353);
      --sl-color-grove-light: color-mix(in srgb, var(--soulo-theme-color) 46%, #9aba93);
      --sl-color-grove-deep: color-mix(in srgb, var(--soulo-theme-color) 45%, #356148);
      --sl-color-ink-light: color-mix(in srgb, var(--soulo-theme-color) 49%, #535a86);
      --sl-color-ink-deep: color-mix(in srgb, var(--soulo-theme-color) 27%, #232443);
    }
    html[data-catalog-layout="night-window"][data-template-theme][data-dim="true"] {
      --sl-tone-page: color-mix(in srgb, var(--soulo-theme-color) 7%, #0a0c11);
      --sl-tone-card: color-mix(in srgb, var(--soulo-theme-color) 9%, #141922);
    }
    html[data-neutral-template][data-template-theme]:not(.soulo-wallpaper) body {
      background-color: var(--sl-tone-page);
    }
    html[data-neutral-template][data-template-theme] [data-soulo-layout-card] {
      background-color: var(--sl-tone-card);
    }
    html[data-neutral-template][data-template-theme] main :is(h1,h2,h3) { color: var(--sl-tone-accent); }
    html[data-template-theme] .soulo-layout-dialog {
      --layout-accent: var(--sl-tone-accent) !important;
      --layout-ink: var(--sl-tone-ink) !important;
      --layout-surface: var(--sl-tone-card) !important;
    }
    html[data-catalog-layout="panorama"][data-template-theme] .panel > form {
      background: var(--sl-wallpaper-glass);
    }
  `;
  document.head.append(css);

  const cards = {
    'app-desk': '.card', 'command-line': 'main, .list', 'daily-index': '.columns > section',
    panorama: '.panel', 'pocket-tools': '.bay', 'quiet-grid': '.month,.tasks',
    'reading-room': '.study-header,.sections', 'tidal-desk': '.cover,.panel-card', 'tile-desk': '.switch,.list li',
    'today-list': '.sheet', 'bookmark-drawer': '#drawer', 'color-study': '.swatches,.search-wrap',
    'daylight-clock': '.clock-frame,main ~ dialog:not(.soulo-layout-dialog)', 'focus-session': '.dial-wrap,.intent-wrap',
    'night-window': '#night-links,.search', 'single-sheet': '.note', 'week-card': '.memo-card,.week',
    'window-seat': '.search-wrap', 'standard-new-tab': '.empty,.links .tile'
  };
  const cardNodes = document.querySelectorAll(cards[configuration.id] || 'main > section,main > article');
  for (const card of cardNodes) card.setAttribute('data-soulo-layout-card', '');
  const root = document.documentElement;
  if (configuration.catalogTemplate) root.dataset.catalogLayout = configuration.id;
  if (supplemental.size) {
    root.style.setProperty('--sl-library-surface', theme.surface || 'Canvas');
    root.style.setProperty('--sl-library-ink', theme.ink || 'CanvasText');
    root.style.setProperty('--sl-library-accent', theme.accent || 'LinkText');
    if (theme.shape === 'terminal') root.style.setProperty('--sl-library-radius', '10px');
  }
  const darkTemplate = /^#[a-f0-9]{6}$/i.test(theme.ink) &&
    [1, 3, 5].reduce((luminance, start, index) =>
      luminance + parseInt(theme.ink.slice(start, start + 2), 16) * [0.299, 0.587, 0.114][index], 0) > 160;
  root.toggleAttribute('data-template-dark', darkTemplate);
  // Map each authored palette without flattening its wallpaper, gradients, or surfaces.
  const paletteTokens = {
    'app-desk': { glass: 'glass glass-strong glass-warm glass-sage', ink: 'ink', muted: 'muted', accent: 'accent mint', line: 'edge edge-soft' },
    'command-line': { page: 'bg', card: 'chassis', tint: 'panel', ink: 'ink', muted: 'muted', accent: 'accent', line: 'edge line' },
    'daily-index': { page: 'paper', card: 'sheet', ink: 'ink rule-strong', muted: 'muted', accent: 'accent', tint: 'accent-soft', line: 'rule' },
    panorama: { ink: 'ink', muted: 'muted' },
    'pocket-tools': { page: 'paper', ink: 'ink', muted: 'muted', card: 'rose-bg', tint: 'sage-bg rose-badge sage-badge', accent: 'rose-accent sage-accent', line: 'rose-edge sage-edge' },
    'quiet-grid': { glass: 'mist', tint: 'sage-glass jade-soft', ink: 'ink-dark', muted: 'muted-dark', accent: 'jade' },
    'tidal-desk': { page: 'bg', glass: 'panel panel-soft', ink: 'ink', muted: 'muted', accent: 'sea-glass', line: 'line edge' },
    'tile-desk': { page: 'paper', card: 'surface', tint: 'surface-tint accent-soft', ink: 'ink', muted: 'muted', accent: 'accent', line: 'edge' },
    'today-list': { page: 'paper', card: 'sheet', tint: 'accent-soft', ink: 'ink', muted: 'muted', accent: 'accent', line: 'line' },
    'bookmark-drawer': { page: 'paper', card: 'card', tint: 'accent-soft', ink: 'ink', muted: 'muted', accent: 'accent', line: 'edge' },
    'color-study': { page: 'paper', glass: 'surface', ink: 'ink', muted: 'muted', accent: 'accent', line: 'glow edge' },
    'daylight-clock': { glass: 'glass glass-strong', ink: 'ink', muted: 'muted', accent: 'gold', line: 'edge edge-soft' },
    'focus-session': { page: 'bg', card: 'ring-bg', ink: 'ink', muted: 'muted', accent: 'accent', 'accent-bloom': 'accent-deep', line: 'edge' },
    'night-window': { page: 'paper', card: 'card', ink: 'ink', muted: 'muted', accent: 'accent', line: 'edge glow' },
    'single-sheet': { page: 'paper', card: 'sheet', ink: 'ink', muted: 'muted', accent: 'accent', tint: 'accent-soft', line: 'rule edge' },
    'week-card': { page: 'paper', card: 'sheet', ink: 'ink', muted: 'muted', accent: 'accent', tint: 'accent-soft', line: 'edge' },
    'window-seat': { page: 'paper', glass: 'card', ink: 'ink', muted: 'muted', accent: 'accent', line: 'edge' }
  }[configuration.id] ?? {};
  if (!readingRoom && !Object.keys(paletteTokens).length) root.setAttribute('data-neutral-template', '');
  let initialTokens;
  let activeAccent = null;
  const applyAppearance = () => {
    const colors = state.colors || {};
    const accent = colors.accent ?? colors.background ?? null;
    if (activeAccent !== accent) {
      activeAccent = accent;
      const flag = readingRoom ? 'data-reading-theme' : 'data-template-theme';
      root.toggleAttribute(flag, Boolean(accent));
      if (accent) root.style.setProperty('--soulo-theme-color', accent);
      else root.style.removeProperty('--soulo-theme-color');
      initialTokens ??= Object.entries(paletteTokens).flatMap(([role, keys]) => keys.split(' ').map(key => {
        const name = '--' + key;
        return { name, role, original: root.style.getPropertyValue(name), priority: root.style.getPropertyPriority(name) };
      }));
      for (const { name, role, original, priority } of initialTokens) {
        if (accent) root.style.setProperty(name, 'var(--sl-tone-' + role + ')', 'important');
        else if (original) root.style.setProperty(name, original, priority);
        else root.style.removeProperty(name);
      }
    }
    if (titleNode) {
      if (state.title) { titleNode.textContent = state.title; replacedTitle = true; }
      else if (replacedTitle) { titleNode.textContent = originalTitle; replacedTitle = false; }
    }
    if (readingRoom) {
      if (accent) root.style.setProperty('--sl-reading-theme', accent);
      else root.style.removeProperty('--sl-reading-theme');
    }
  };
  let shortcutIconCount = 0;
  const shortcutIcon = item => {
    const svg = (tag, attributes) => {
      const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
      for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, value);
      return node;
    };
    const id = 'soulo-layout-icon-' + ++shortcutIconCount;
    const icon = svg('svg', { class: 'sl-symbol', viewBox: '0 0 16 16', 'aria-hidden': 'true' });
    const tint = svg('filter', { id, 'color-interpolation-filters': 'sRGB' });
    tint.append(svg('feFlood', { 'flood-color': 'currentColor' }), svg('feComposite', { operator: 'in', in2: 'SourceAlpha' }));
    icon.append(tint, svg('image', {
      width: 16, height: 16, filter: 'url(#' + id + ')',
      href: 'soulo-asset://symbol/' + encodeURIComponent(item.icon)
    }));
    return icon;
  };
  const applyShortcuts = () => {
    const selection = shortcuts();
    const buttons = selection.map(id => {
      if (shortcutButtons.has(id)) return shortcutButtons.get(id);
      const item = shortcutOptions.get(id);
      const button = make('button');
      button.dataset.souloAction = id;
      if (dockHasIcons) {
        const icon = shortcutIcon(item);
        const badgeClass = configuration.id === 'tidal-desk' ? 'dock-icon' : configuration.id === 'tile-desk' ? 'tool-badge' : '';
        if (badgeClass) {
          const badge = make('span', badgeClass);
          badge.append(icon);
          button.append(badge);
        } else button.append(icon);
      }
      button.append(make('span', 'sl-dock-label', item.compactLabel ?? item.label));
      button.addEventListener('click', event => {
        if (event.isTrusted) send('layoutAction', id);
      });
      shortcutButtons.set(id, button);
      return button;
    });
    const local = Array.from(shortcutBar.children).filter(node => !shortcutOptions.has(node.dataset.souloAction));
    const desired = [...buttons, ...local];
    if (desired.length !== shortcutBar.childElementCount ||
        desired.some((button, index) => button !== shortcutBar.children[index])) shortcutBar.replaceChildren(...desired);
    const columns = configuration.id === 'quiet-grid' ? desired.length : Math.min(5, desired.length);
    shortcutBar.style.setProperty('--sl-dock-columns', Math.max(1, columns));
    shortcutBar.toggleAttribute('data-dense', selection.length >= 4);
    for (const id of selection) {
      const item = shortcutOptions.get(id);
      if (!item.compactLabel) continue;
      const button = shortcutButtons.get(id);
      const label = button?.querySelector('.sl-dock-label');
      if (label && label.textContent !== item.compactLabel) label.textContent = item.compactLabel;
      button?.setAttribute('aria-label', item.label);
    }
    shortcutBar.toggleAttribute('data-soulo-layout-hidden', desired.length === 0);
    if (selection.length) shortcutBar.hidden = false;
  };
  const isVisible = id => {
    if (readingRoom && id === 'recent') return state.readingRoomShowsRecents !== false;
    if (supplemental.has(id)) return shownCollections.has(id);
    return !hidden.has(id);
  };
  let collectionVisibility;
  const apply = () => {
    for (const [node, id] of sectionNodes) {
      if (node === shortcutBar) continue;
      node.toggleAttribute('data-soulo-layout-hidden', !isVisible(id) || hiddenEntries.has(individualNodes.get(node)));
    }
    for (const [node, id] of individualNodes) {
      if (!sectionNodes.has(node)) node.toggleAttribute('data-soulo-layout-hidden', hiddenEntries.has(id));
    }
    if (shortcutBar) applyShortcuts();
    applyAppearance();
    for (const group of groups.values()) {
      const live = group.slice().sort(documentOrder);
      const desired = ordered(group);
      if (live.every((entry, index) => entry === desired[index])) continue;
      const slots = live.map(({ node }) => {
        const marker = document.createComment('');
        node.before(marker);
        return marker;
      });
      slots.forEach((slot, index) => slot.replaceWith(desired[index].node));
    }
    if (supplemental.size || readingRoom || configuration.id === 'tile-desk') {
      const visible = [...catalogCollections].filter(isVisible).join(',');
      if (visible !== collectionVisibility) {
        collectionVisibility = visible;
        document.dispatchEvent(new Event('soulo:catalog-collections-layout'));
      }
    }
  };
  const persist = () => {
    state.hidden = Array.from(hidden);
    state.hiddenEntries = Array.from(hiddenEntries);
    state.shownCollections = Array.from(shownCollections);
    send('layout', JSON.stringify(state));
  };
  apply();
  let dialog;
  let list;
  let expandedShortcut = null;
  const switchRow = (title, value, update) => {
    const row = make('li', 'sl-row');
    const label = make('label', 'sl-label');
    const check = make('input');
    check.type = 'checkbox';
    check.checked = value;
    check.addEventListener('change', event => {
      if (!event.isTrusted) return;
      update(check.checked);
      apply();
      persist();
    });
    label.append(check, document.createTextNode(title));
    row.append(label);
    return row;
  };
  const defaultAccent = theme.accent || '#2374c8';
  const renderAppearance = () => {
    const rows = [];
    if (titleNode) {
      const row = make('li', 'sl-row sl-option sl-name-row');
      const label = make('label', '', words('title'));
      const input = make('input', 'sl-title-input');
      input.id = 'sl-edit-title';
      label.htmlFor = input.id;
      input.maxLength = 80;
      input.value = state.title ?? originalTitle;
      input.addEventListener('input', event => {
        if (!event.isTrusted) return;
        state.title = input.value.trim() || null;
        applyAppearance();
      });
      input.addEventListener('change', event => { if (event.isTrusted) persist(); });
      row.append(label, input);
      rows.push(row);
    }
    const row = make('li', 'sl-row sl-option');
    const name = words('theme');
    const label = make('label', '', name);
    const picker = make('input');
    picker.id = 'sl-pick-accent';
    label.htmlFor = picker.id;
    picker.type = 'color';
    picker.value = state.colors?.accent ?? state.colors?.background ?? defaultAccent;
    const reset = make('button', '', words('original'));
    reset.setAttribute('aria-label', words('resetColor').replace('%@', name));
    reset.disabled = !state.colors;
    picker.addEventListener('input', event => {
      if (!event.isTrusted) return;
      state.colors = { accent: picker.value };
      reset.disabled = false;
      applyAppearance();
    });
    picker.addEventListener('change', event => { if (event.isTrusted) persist(); });
    reset.addEventListener('click', event => {
      if (!event.isTrusted || !state.colors) return;
      state.colors = null;
      picker.value = defaultAccent;
      reset.disabled = true;
      applyAppearance();
      persist();
    });
    row.append(label, picker, reset);
    rows.push(row);
    return rows;
  };
  const renderSettings = (panel, focus) => {
    indexControls();
    const scrollTop = panel.scrollTop;
    const group = (title, rows, count) => {
      const section = make('section', 'sl-settings-group');
      const heading = make('h3', '', title);
      if (count) heading.append(make('small', '', count));
      const list = make('ul', 'sl-list');
      list.append(...rows);
      section.append(heading, list);
      return section;
    };
    const chosen = shortcuts();
    const update = (selection, focus) => {
      state.shortcutActions = selection;
      delete state.readingRoomShortcuts;
      hidden.delete(shortcutSection?.id);
      expandedShortcut = null;
      apply();
      persist();
      renderSettings(panel, focus);
    };
    const triggerSelector = index => '[data-shortcut-trigger="' + index + '"]';
    const grid = (id, index, item) => {
      const wrap = make('li', 'sl-shortcut-popdown');
      wrap.id = 'sl-shortcut-options';
      const choices = make('div', 'sl-shortcut-grid');
      choices.setAttribute('role', 'group');
      choices.setAttribute('aria-labelledby', 'sl-shortcut-trigger-' + index);
      const available = Array.from(shortcutOptions.values()).filter(option => !chosen.includes(option.id));
      if (item) available.unshift(item);
      const choose = (event, value) => {
        if (!event.isTrusted) return;
        const selection = chosen.slice();
        selection.splice(index, 1, ...(value ? [value] : []));
        update(selection, event.detail === 0 ? triggerSelector(Math.min(index, selection.length)) : null);
      };
      for (const option of available) {
        const button = make('button', 'sl-shortcut-choice');
        if (option.id === id) button.setAttribute('aria-current', 'true');
        button.setAttribute('aria-label', option.label);
        button.append(shortcutIcon(option), make('span', 'sl-choice-label', option.compactLabel ?? option.label));
        button.addEventListener('click', event => choose(event, option.id));
        choices.append(button);
      }
      wrap.append(choices);
      if (item) {
        const remove = make('button', 'sl-shortcut-remove', words('emptyShortcut'));
        remove.addEventListener('click', event => choose(event, ''));
        wrap.append(remove);
      }
      return wrap;
    };
    const picker = (id, index) => {
      const row = make('li', 'sl-row');
      const item = shortcutOptions.get(id);
      const expanded = expandedShortcut === index;
      const trigger = make('button', 'sl-shortcut-picker');
      trigger.id = 'sl-shortcut-trigger-' + index;
      trigger.dataset.shortcutTrigger = index;
      trigger.setAttribute('aria-expanded', String(expanded));
      if (expanded) trigger.setAttribute('aria-controls', 'sl-shortcut-options');
      else if (!item) trigger.classList.add('sl-add-shortcut');
      const icon = shortcutIcon(item ?? { icon: 'plus.circle' });
      icon.classList.add('sl-shortcut-icon');
      const chevron = shortcutIcon({ icon: 'chevron.down' });
      chevron.classList.add('sl-shortcut-chevron');
      trigger.append(icon, make('span', 'sl-shortcut-label', item?.label ?? words('addShortcut')), chevron);
      trigger.addEventListener('click', event => {
        if (!event.isTrusted) return;
        expandedShortcut = expanded ? null : index;
        renderSettings(panel, event.detail === 0 ? triggerSelector(index) : null);
        panel.querySelector('#sl-shortcut-options')?.scrollIntoView({ block: 'nearest' });
      });
      row.append(trigger);
      if (item && chosen.length > 1) {
        for (const [step, glyph, title] of [[-1, '←', labels.moveEarlier], [1, '→', labels.moveLater]]) {
          const arrow = make('button', 'sl-arrow', glyph);
          const next = index + step;
          arrow.dataset.shortcutMove = index + ':' + step;
          arrow.setAttribute('aria-label', title.replace('%@', item.label));
          arrow.disabled = next < 0 || next >= chosen.length;
          arrow.addEventListener('click', event => {
            if (!event.isTrusted || arrow.disabled) return;
            const selection = chosen.slice();
            [selection[index], selection[next]] = [selection[next], selection[index]];
            update(selection, event.detail === 0 ? '[data-shortcut-move="' + next + ':' + -step + '"]' : null);
          });
          row.append(arrow);
        }
      }
      return expanded ? [row, grid(id, index, item)] : [row];
    };
    const sections = [];
    if (shortcutBar) {
      const pickers = chosen.flatMap(picker);
      if (chosen.length < configuration.shortcutLimit) pickers.push(...picker('', chosen.length));
      sections.push(group(words('shortcuts'), pickers, chosen.length + ' / ' + configuration.shortcutLimit));
    }
    const content = renderContents();
    if (content.length) sections.push(group(words('contents'), content));
    for (const [isSearch, key] of [[true, 'searchButtons'], [false, 'templateButtons']]) {
      const buttons = Array.from(individual.values()).filter(entry => entry.search === isSearch).map(entry =>
        switchRow(entry.label, !hiddenEntries.has(entry.id), show => {
          if (show) hiddenEntries.delete(entry.id);
          else hiddenEntries.add(entry.id);
        }));
      if (buttons.length) sections.push(group(words(key), buttons));
    }
    sections.push(group(words('appearance'), renderAppearance()));
    panel.replaceChildren(...sections);
    panel.scrollTop = scrollTop;
    if (focus) panel.querySelector(focus)?.focus({ preventScroll: true });
  };

  const render = () => renderSettings(list);
  const renderContents = () => {
    const rows = [];
    const sortedGroups = Array.from(groups.values(), group => ordered(group).filter(entry => entry.node !== shortcutBar));
    for (const group of sortedGroups) {
      group.forEach((entry, index) => {
        const isReadingRecents = readingRoom && entry.id === 'recent';
        const row = switchRow(entry.label, isVisible(entry.id), show => {
          if (isReadingRecents) state.readingRoomShowsRecents = show;
          else if (supplemental.has(entry.id)) {
            if (show) shownCollections.add(entry.id);
            else shownCollections.delete(entry.id);
          }
          else if (show) hidden.delete(entry.id);
          else hidden.add(entry.id);
        });
        if (group.length > 1) {
          for (const [step, glyph, title] of [[-1, '↑', labels.up], [1, '↓', labels.down]]) {
            const arrow = make('button', 'sl-arrow', glyph);
            const next = index + step;
            arrow.dataset.row = entry.id;
            arrow.dataset.move = String(step);
            arrow.setAttribute('aria-label', title.replace('%@', entry.label));
            arrow.disabled = next < 0 || next >= group.length;
            arrow.addEventListener('click', event => {
              if (!event.isTrusted || arrow.disabled) return;
              [group[index], group[next]] = [group[next], group[index]];
              state.order = sortedGroups.flat().map(item => item.id);
              apply();
              persist();
              render();
              const replacements = Array.from(list.querySelectorAll('[data-row]')).filter(node =>
                node.dataset.row === entry.id && !node.disabled);
              (replacements.find(node => node.dataset.move === String(step)) ?? replacements[0])?.focus({ preventScroll: true });
            });
            row.append(arrow);
          }
        }
        rows.push(row);
      });
    }
    return rows;
  };

  const buildDialog = () => {
    const style = make('style');
    style.textContent = `
    .soulo-layout-dialog {
      --layout-surface: var(--menu, #242630);
      --layout-ink: var(--ink, #f4f5fa);
      --layout-accent: var(--accent, #76b5ff);
      box-sizing: border-box; position: fixed; inset: 0; margin: auto;
      width: min(440px, calc(100% - 30px)); max-height: min(74dvh, 640px);
      padding: 0; overflow: hidden auto; overscroll-behavior: contain;
      border: 1px solid color-mix(in srgb, var(--layout-ink) 18%, transparent); border-radius: 23px;
      color: var(--layout-ink); background: var(--layout-surface); text-align: start;
      font: 15px/1.4 -apple-system, system-ui, sans-serif;
      user-select: none; -webkit-user-select: none; -webkit-touch-callout: none;
      box-shadow: 0 22px 70px rgba(0,0,0,.30);
    }
    .soulo-layout-dialog::backdrop { background: rgba(0,0,0,.41); }
    .soulo-layout-dialog[data-shape="terminal"] { border-radius: 10px; font-family: ui-monospace, Menlo, monospace; }
    .soulo-layout-dialog[data-shape="paper"] { border-radius: 13px; }
    .soulo-layout-dialog[data-shape="paper"] .sl-name { font-family: ui-serif, Georgia, serif; }
    .soulo-layout-dialog[data-shape="glass"] {
      background: color-mix(in srgb, var(--layout-surface) 91%, transparent);
      backdrop-filter: blur(22px);
    }
    .soulo-layout-dialog .sl-head, .soulo-layout-dialog .sl-foot { padding: 14px 16px; }
    .soulo-layout-dialog .sl-head { border-bottom: 1px solid color-mix(in srgb, var(--layout-ink) 14%, transparent); }
    .soulo-layout-dialog .sl-name {
      display: block; color: var(--layout-accent); font-size: 13px; font-weight: 600; margin: 0 0 5px;
    }
    .soulo-layout-dialog .sl-title {
      display: block; margin: 0; padding: 0; color: inherit; font: inherit; font-size: 20px; font-weight: 700;
    }
    .soulo-layout-dialog .sl-head p { color: inherit; opacity: .76; margin: 5px 0 0; font: inherit; font-size: 13px; }
    .soulo-layout-dialog .sl-list { list-style: none; margin: 0; padding: 0 12px; }
    .soulo-layout-dialog .sl-option { padding: 5px 3px; gap: 10px; }
    .soulo-layout-dialog .sl-option label { flex: 1; }
    .soulo-layout-dialog input[type="color"] {
      flex: 0 0 44px; width: 44px; height: 38px; background: none; border: 0; cursor: pointer;
    }
    .soulo-layout-dialog input[type="color"]::-webkit-color-swatch-wrapper { padding: 5px 2px; }
    .soulo-layout-dialog input[type="color"]::-webkit-color-swatch {
      border: 1px solid color-mix(in srgb, var(--layout-ink) 25%, transparent);
      border-radius: 7px;
    }
    .soulo-layout-dialog .sl-title-input {
      display: block; flex: 1; inline-size: 100%; block-size: 42px; width: 100%;
      padding: 5px 10px; border-radius: 8px; border: 1px solid currentColor; font: inherit; font-size: max(16px, 1em);
      color: var(--layout-ink); background: transparent;
      -webkit-user-select: text; user-select: text;
    }
    .soulo-layout-dialog .sl-name-row { display: grid; align-items: start; gap: 5px; }
    .soulo-layout-dialog .sl-settings { margin-inline-start: auto; }
    .soulo-layout-dialog .sl-row {
      display: flex; align-items: center; gap: 3px; min-height: 46px;
      border-bottom: 1px solid color-mix(in srgb, var(--layout-ink) 13%, transparent);
    }
    .soulo-layout-dialog .sl-label {
      display: flex; flex: 1; min-width: 0; align-items: center; gap: 8px; padding: 3px 4px;
      text-align: start; margin: 0; font: inherit; overflow-wrap: anywhere;
    }
    .soulo-layout-dialog .sl-label:has(input) { cursor: pointer; min-height: 44px; }
    .soulo-layout-dialog input {
      flex: 0 0 19px; inline-size: 19px; block-size: 19px; margin: 0; padding: 0;
      appearance: auto; accent-color: var(--layout-accent);
    }
    .soulo-layout-dialog button {
      flex: none; display: inline-grid; place-items: center; width: auto; min-height: 44px; padding: 0;
      border: 0; background: none; color: var(--layout-accent); font: inherit; cursor: pointer;
    }
    .soulo-layout-dialog button.sl-arrow { width: 36px; padding: 0; font-size: 20px; }
    .soulo-layout-dialog button:disabled { opacity: .28; cursor: default; }
    .soulo-layout-dialog .sl-foot { display: flex; justify-content: space-between; gap: 12px; }
    .soulo-layout-dialog .sl-done {
      min-width: 72px; padding: 5px 15px; border-radius: 11px; font-weight: 650;
      background: color-mix(in srgb, var(--layout-accent) 21%, var(--layout-surface));
    }
    .soulo-layout-dialog :is(button, input):focus-visible { outline: 2px solid var(--layout-accent) !important; outline-offset: -2px; }
    .soulo-layout-dialog {
      display: none; max-height: min(82dvh, 660px);
    }
    .soulo-layout-dialog[open] { display: flex; flex-direction: column; overflow: hidden; }
    .soulo-layout-dialog .sl-head { flex: none; }
    .soulo-layout-dialog .sl-title { color: var(--layout-ink); }
    .soulo-layout-dialog .sl-panel {
      overflow: auto; overscroll-behavior: contain;
    }
    .sl-settings-group { padding: 13px 16px 3px; }
    .sl-settings-group + .sl-settings-group { border-top: 1px solid color-mix(in srgb, var(--layout-ink) 14%, transparent); }
    .sl-settings-group > h3 { color: var(--layout-accent); font-size: 14px; margin: 0; }
    .sl-settings-group > h3 small { float: inline-end; font-size: 12px; font-weight: 500; font-variant-numeric: tabular-nums; }
    .sl-settings-group .sl-list { padding: 0; }
    .sl-settings-group .sl-row:last-child { border-bottom: 0; }
    .sl-settings-group button.sl-shortcut-picker {
      flex: 1; min-width: 0; min-height: 44px; padding: 4px 5px; color: var(--layout-ink);
      display: flex; align-items: center; gap: 9px; border-radius: 8px; text-align: start;
    }
    .sl-settings-group .sl-shortcut-icon { width: 16px; height: 16px; object-fit: contain; }
    .sl-settings-group .sl-shortcut-label { flex: 1; min-width: 0; overflow-wrap: anywhere; }
    .sl-settings-group .sl-shortcut-chevron { --sl-symbol-width: 10px; height: 8px; opacity: .74; }
    .sl-settings-group button.sl-shortcut-picker[aria-expanded="true"],
    .sl-settings-group button.sl-add-shortcut { color: var(--layout-accent); font-weight: 600; }
    .sl-settings-group .sl-shortcut-picker[aria-expanded="true"] .sl-shortcut-chevron { transform: rotate(180deg); }
    .sl-shortcut-popdown {
      background: color-mix(in srgb, var(--layout-accent) 7%, var(--layout-surface));
      border: 1px solid color-mix(in srgb, var(--layout-accent) 19%, transparent);
      border-radius: 11px; margin-block: 4px 10px; padding: 6px;
    }
    .sl-shortcut-grid {
      display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 67px), 1fr)); gap: 4px;
      max-height: min(222px, 38dvh); overflow: auto; overscroll-behavior: contain;
      scroll-padding-block: 4px; padding: 2px;
    }
    .soulo-layout-dialog .sl-shortcut-choice {
      min-width: 0; min-height: 58px; padding: 7px 3px; gap: 4px;
      display: grid; align-content: center; justify-items: center; border-radius: 8px;
      border: 1px solid transparent; color: var(--layout-ink);
      text-align: center; font-size: 12px; line-height: 1.2; overflow-wrap: anywhere;
    }
    .sl-shortcut-choice .sl-symbol { --sl-symbol-width: 19px; height: 19px; }
    .sl-choice-label { width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .soulo-layout-dialog .sl-shortcut-choice[aria-current="true"] {
      background: color-mix(in srgb, var(--layout-accent) 15%, var(--layout-surface));
      border-color: color-mix(in srgb, var(--layout-accent) 45%, transparent);
      color: var(--layout-accent); font-weight: 650;
    }
    .soulo-layout-dialog .sl-shortcut-choice:active {
      background: color-mix(in srgb, var(--layout-accent) 19%, var(--layout-surface));
    }
    .soulo-layout-dialog .sl-shortcut-remove { padding-inline: 7px; }
    .soulo-layout-dialog .sl-foot {
      flex: none; border-top: 1px solid color-mix(in srgb, var(--layout-ink) 14%, transparent);
    }
    `;
    document.head.append(style);
    dialog = make('dialog', 'soulo-layout-dialog');
    dialog.dataset.shape = theme.shape;
    dialog.dataset.template = configuration.id;
    for (const [key, value] of Object.entries(theme)) {
      if (key !== 'shape' && value) dialog.style.setProperty('--layout-' + key, value);
    }
    if (/^#[a-f0-9]{6}$/i.test(theme.surface)) {
      const red = parseInt(theme.surface.slice(1, 3), 16);
      const green = parseInt(theme.surface.slice(3, 5), 16);
      const blue = parseInt(theme.surface.slice(5, 7), 16);
      dialog.style.colorScheme = red * 0.299 + green * 0.587 + blue * 0.114 > 160 ? 'light' : 'dark';
    }
    const header = make('div', 'sl-head');
    const name = document.title.trim() || configuration.name;
    if (name) header.append(make('span', 'sl-name', name.slice(0, 88)));
    const title = make('h2', 'sl-title', labels.title);
    title.id = 'soulo-layout-title';
    title.tabIndex = -1;
    title.autofocus = true;
    dialog.setAttribute('aria-labelledby', title.id);
    header.append(title);
    if (!shortcutBar) header.append(make('p', '', labels.help));
    const panel = make('div', 'sl-panel');
    list = panel;
    const footer = make('div', 'sl-foot');
    const reset = make('button', '', labels.reset);
    const done = make('button', 'sl-done', labels.done);
    reset.addEventListener('click', event => {
      if (!event.isTrusted) return;
      state = { hidden: [], order: [] };
      expandedShortcut = null;
      hidden.clear();
      hiddenEntries.clear();
      shownCollections.clear();
      applyDefaults();
      apply();
      persist();
      render();
    });
    done.addEventListener('click', event => { if (event.isTrusted) dialog.close(); });
    dialog.addEventListener('click', event => { if (event.target === dialog) dialog.close(); });
    footer.append(reset);
    if (configuration.liveHome && !shortcutBar) {
      const settings = make('button', 'sl-settings', words('settings'));
      settings.addEventListener('click', event => {
        if (!event.isTrusted) return;
        dialog.close();
        send('layoutAction', 'settings');
      });
      footer.append(settings);
    }
    footer.append(done);
    dialog.append(header);
    dialog.append(panel, footer);
    document.body.append(dialog);
  };

  const interactive = 'a,button,form,input,textarea,select,label,summary,[contenteditable],[tabindex],[role="button"],[role="link"],[role="dialog"],dialog,video,h1,h2,h3,p,[data-soulo-action],[data-soulo-surface]';
  const isBlank = event => event.target instanceof Element && !event.target.closest(interactive) &&
    !document.activeElement?.matches('input,textarea,[contenteditable]') &&
    !document.querySelector('dialog[open]') &&
    !document.documentElement.classList.contains('soulo-hide-toolbar');
  const open = () => {
    if (dialog?.open || document.querySelector('dialog[open]')) return;
    if (!dialog) buildDialog();
    render();
    dialog.showModal();
    dialog.querySelector('.sl-title').focus({ preventScroll: true });
    send('layoutOpen', 'true');
  };
  document.addEventListener('close', event => {
    if (event.target === dialog) {
      expandedShortcut = null;
      send('layoutOpen', 'false');
    }
  }, true);

  let press;
  const cancel = () => {
    if (press) clearTimeout(press.timer);
    press = null;
  };
  window.addEventListener('pointerdown', event => {
    cancel();
    if (!event.isTrusted || !event.isPrimary || event.button !== 0 || !isBlank(event)) return;
    press = { x: event.clientX, y: event.clientY, timer: setTimeout(() => { cancel(); open(); }, 500) };
  }, { passive: true });
  window.addEventListener('pointermove', event => {
    if (press && Math.hypot(event.clientX - press.x, event.clientY - press.y) > 10) cancel();
  }, { passive: true });
  for (const name of ['pointerup', 'pointercancel', 'scroll']) {
    window.addEventListener(name, cancel, { capture: true, passive: true });
  }
  window.addEventListener('contextmenu', event => {
    if (!event.isTrusted || !isBlank(event)) return;
    event.preventDefault();
    cancel();
    open();
  });
})();
