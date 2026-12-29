#!/usr/bin/env python3
"""Build crawlable directory HTML from local data; use --check in validation."""
import argparse
import hashlib
import html
import json
from pathlib import Path
import re
from urllib.parse import quote, urljoin, urlparse

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / 'website'
BASE = 'https://soulo.dkluge.com/'
ICONS = {
    'puzzle': '<path d="M9 3h6v4a3 3 0 1 1 4 4h2v10H3V11h4a3 3 0 1 0 2-4V3Z"/>',
    'store': '<path d="M4 9h16l-1.5-5h-13L4 9Z"/><path d="M5 9v11h14V9M9 20v-6h6v6"/>',
    'play': '<path d="m9 5 11 7-11 7V5Z"/>',
    'film': '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4m10 0h4M3 15h4m10 0h4"/>',
    'tv': '<rect x="3" y="7" width="18" height="14" rx="3"/><path d="m8 3 4 4 4-4"/>',
    'spark': '<path d="m12 3 2.5 6.5L21 12l-6.5 2.5L12 21l-2.5-6.5L3 12l6.5-2.5L12 3Z"/>',
    'search': '<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 5 5"/>',
    'cloud': '<path d="M7 18a5 5 0 0 1-1-10 7 7 0 0 1 13 1 4.5 4.5 0 0 1-1 9H7Z"/>',
    'caption': '<rect x="2" y="5" width="20" height="14" rx="3"/><path d="M10 9a3 3 0 1 0 0 6m9-6a3 3 0 1 0 0 6"/>',
    'heart': '<path d="M20.8 4.6a5.5 5.5 0 0 0-7.8 0l-1 1-1-1a5.5 5.5 0 0 0-7.8 7.8L12 21l8.8-8.6a5.5 5.5 0 0 0 0-7.8Z"/>',
    'globe': '<circle cx="12" cy="12" r="9"/><ellipse cx="12" cy="12" rx="4" ry="9"/><path d="M3 12h18"/>',
    'tool': '<path d="m14 6 4 4M4 20l4-1L20 7l-3-3L5 16l-1 4Z"/>',
    'wrench': '<path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94L14.7 6.3Z"/>',
    'grid': '<rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/>',
    'arrow': '<path d="M5 12h14m-6-6 6 6-6 6"/>',
    'external': '<path d="M8 5h11v11M19 5 5 19"/>',
    'copy': '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M15 8V4a1 1 0 0 0-1-1H4a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h4"/>',
    'code': '<path d="m8 6-6 6 6 6m8-12 6 6-6 6m-3-14-2 16"/>',
    'academic': '<path d="m2 9 10-5 10 5-10 5L2 9Zm4 2v6c4 3 8 3 12 0v-6m4-2v7"/>',
    'social': '<path d="M4 4h16v12H9l-5 4V4Z"/><path d="M8 8h8M8 12h5"/>',
    'shopping': '<path d="M5 7h14l2 14H3L5 7Z"/><path d="M8 8V6a4 4 0 0 1 8 0v2"/>',
    'image': '<rect x="3" y="3" width="18" height="18" rx="3"/><circle cx="8" cy="8" r="1"/><path d="m3 17 6-6 4 4 3-3 5 5"/>',
    'book': '<path d="M12 5c-3-2-6-2-10-1v15c4-1 7-1 10 1 3-2 6-2 10-1V4c-4-1-7-1-10 1Zm0 0v15"/>',
    'chevron': '<path d="m6 9 6 6 6-6"/>',
    'magnet': '<path d="M3 4h4v8a5 5 0 0 0 10 0V4h4v8a9 9 0 0 1-18 0V4Z"/><path d="M3 8h4m10 0h4"/>',
    'chart': '<path d="M3 3v18h18M6 15l5-5 4 3 6-7"/>',
    'headphones': '<path d="M3 14v-3a9 9 0 0 1 18 0v3"/><rect x="3" y="12" width="5" height="9" rx="2"/><rect x="16" y="12" width="5" height="9" rx="2"/>',
    'mic': '<rect x="9" y="2" width="6" height="13" rx="3"/><path d="M5 10v2a7 7 0 0 0 14 0v-2m-7 9v3m-4 0h8"/>',
    'radio': '<rect x="3" y="8" width="18" height="13" rx="3"/><path d="m5 8 14-5M7 12h4M7 16h2"/><circle cx="16" cy="15" r="2"/>',
}
SOURCE_ICONS = {
    'search.yahoo.com': 'favicons/yahoo.co.jp.png',
    'search.yahoo.co.jp': 'favicons/yahoo.co.jp.png',
    'google.co.jp': 'favicons/google.com.png',
    'zh.wikipedia.org': 'favicons/wikipedia.org.png',
    'en.wikipedia.org': 'favicons/wikipedia.org.png',
    'xueshu.baidu.com': 'favicons/baidu.com.png',
    'x.com': 'favicons/twitter.com.png',
    'search.bilibili.com': 'favicons/bilibili.com.png',
    'manga.bilibili.com': 'favicons/bilibili.com.png',
    's.weibo.com': 'favicons/weibo.com.png',
    's.m.taobao.com': 'favicons/taobao.com.png',
    'so.m.jd.com': 'favicons/jd.com.png',
    'zh.z-library.sk': 'favicons/z-library.sk.png',
    'm.iqiyi.com': 'images/movie-icons/site-iqiyi-com.png',
    'm.sogou.com': 'favicons/weixin.sogou.com.png',
    'v.qq.com': 'images/movie-icons/site-v-qq-com.png',
    'so.mgtv.com': 'images/movie-icons/site-mgtv-com.png',
}


def icon(name):
    return f'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{ICONS[name]}</svg>'


def esc(value):
    return html.escape(str(value), quote=True)


def outbound_rel(url):
    host = (urlparse(url).hostname or '').rstrip('.')
    if any(host == domain or host.endswith('.' + domain) for domain in ('dkluge.com', 'niupanpan.com')):
        return 'noopener noreferrer'
    return 'noopener noreferrer nofollow'


def jsonld(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).replace('<', '\\u003c')


def navigation(page):
    template = (ROOT/'scripts/templates/navigation.html').read_text().strip()
    for key, file in [('home', 'index.html'), ('custom_market', 'custom-market.html'), ('directory', 'directory.html')]:
        current = ' aria-current="page"' if page == file else ''
        if key == 'directory' and page in {'movies.html', 'resources.html', 'reading.html', 'music.html', 'stocks.html'}:
            current = ' aria-current="location"'
        template = template.replace('{{'+key+'_current}}', current)
    for name in ['store', 'grid']:
        template = template.replace('{{nav_'+name+'}}', icon(name))
    return template


def movie_mark(site, css_class):
    style = ''
    if path := site.get('icon'):
        assert re.fullmatch(r'(?:images/(?:movie|reading|music|stock|directory)-icons/[a-z0-9-]+|favicons/[a-z0-9.-]+)\.png', path), path
        assert (SITE/path).is_file(), f'Missing site icon: {path}'
        content = f'<img src="{esc(path)}" width="32" height="32" alt="" loading="lazy" decoding="async" />'
        css_class += ' has-icon'
        style = f' style="--site-logo:url(\'{esc(path)}\')"'
    else:
        content = esc(site['mark'])
    return f'<span class="{css_class}" aria-hidden="true"{style}>{content}</span>'


def version_assets(html_text):
    def repl(match):
        attr, name = match.group(1), match.group(2)
        path = SITE / name
        if not path.is_file():
            return match.group(0)
        digest = hashlib.sha256(path.read_bytes()).hexdigest()[:8]
        return f'{attr}="{name}?v={digest}"'
    return re.sub(r'\b(href|src|data-src-(?:zh|en))="([A-Za-z0-9_.-]+\.(?:css|js)|images/web/[A-Za-z0-9_.-]+\.webp)(?:\?v=[^"]*)?"', repl, html_text)


def finish_page(html_text, page):
    footer = []
    for key, name, href in [
        ('customMarket', '自定义市场', 'custom-market.html'),
        ('directoryMenu', '导航', 'directory.html'),
        ('tools', '在线工具', 'https://www.dkluge.com/zh/bag'),
        ('weishu', '微书笔记', 'https://weishu.dkluge.com/'),
        ('litiva', 'Litiva', 'https://litiva.dkluge.com/'),
        ('privacy', '隐私政策', 'privacy.html'),
        ('support', '技术支持', 'https://www.dkluge.com/contact-us'),
    ]:
        current = ' aria-current="page"' if href == page else ''
        external = f' target="_blank" rel="{outbound_rel(href)}"' if key in ('tools', 'weishu', 'litiva') else ''
        footer.append(f'<a href="{href}" data-i18n="{key}"{current}{external}>{name}</a>')
    html_text = re.sub(r'(<div class="footer-links">).*?(</div>)', lambda m: m[1]+''.join(footer)+m[2], html_text, flags=re.S)
    # Refresh cached market pages when the shared header changes. Preserve module links.
    nav_version = hashlib.sha256((ROOT/'scripts/templates/navigation.html').read_bytes()).hexdigest()[:8]
    def market_link(match):
        module = match[1]
        prefix = f'?module={module}&amp;' if module else '?'
        return f'href="custom-market.html{prefix}v={nav_version}"'
    html_text = re.sub(r'href="custom-market\.html(?:\?module=([\w-]+))?(?:(?:\?|&amp;)v=[a-f0-9]+)?"',
                       market_link, html_text)
    return version_assets(html_text)


def bilingual(zh, en):
    return f' data-text-zh="{esc(zh)}" data-text-en="{esc(en)}"' if en else ''


def build_existing_page(file):
    source = (SITE/file).read_text()
    replacement = navigation(file)
    if '<!-- site-nav:start -->' in source:
        source = re.sub(r'<!-- site-nav:start -->.*?<!-- site-nav:end -->', lambda _:replacement, source, count=1, flags=re.S)
    elif file == 'index.html':
        source = re.sub(r'<header class="site-header">.*?</header>', lambda _:replacement, source, count=1, flags=re.S)
    else:
        source = re.sub(r'<div class="privacy-topbar">.*?</div>\s*<nav class="privacy-directory-links".*?</nav>', lambda _:replacement, source, count=1, flags=re.S)
    if 'href="navigation.css?' not in source:
        source = source.replace('</head>', '    <link rel="stylesheet" href="navigation.css?v=20261030b" />\n</head>')
    return finish_page(source, file)


def directory_graph(data, page_file, page_title, breadcrumb_name, list_name, summary_suffix):
    sites, categories = data['sites'], data['categories']
    return {
        '@context': 'https://schema.org', '@graph': [
            {'@type': 'WebSite', '@id': BASE+'#website', 'name': 'Soulo', 'url': BASE},
            {'@type': 'CollectionPage', '@id': BASE+page_file+'#webpage', 'url': BASE+page_file, 'name': page_title, 'description': f'按 {len(categories)} 个分类整理的 {len(sites)} 个{summary_suffix}。', 'inLanguage': 'zh-CN', 'dateModified': data['updated'], 'isPartOf': {'@id': BASE+'#website'}, 'breadcrumb': {'@id': BASE+page_file+'#breadcrumb'}, 'mainEntity': {'@id': BASE+page_file+'#directory'}, 'about': [{'@type':'Thing', 'name':c['name']} for c in categories]},
            {'@type': 'BreadcrumbList', '@id': BASE+page_file+'#breadcrumb', 'itemListElement': [{'@type':'ListItem','position':1,'name':'Soulo','item':BASE},{'@type':'ListItem','position':2,'name':breadcrumb_name,'item':BASE+page_file}]},
            {'@type': 'ItemList', '@id': BASE+page_file+'#directory', 'name':list_name, 'numberOfItems': len(sites), 'itemListOrder':'https://schema.org/ItemListUnordered', 'itemListElement':[{'@type':'ListItem','position':i+1,'item':{'@type':'WebSite','name':s['name'],'url':s['url'],'description':s['description']}} for i,s in enumerate(sites)]},
        ]}


def build_directory(data, template_file, page_file, page_title, breadcrumb_name, list_name, summary_suffix, extra_tokens=None):
    sites, categories = data['sites'], data['categories']
    ids, urls = set(), set()
    for site in sites:
        assert site['id'] not in ids, f"Duplicate ID: {site['id']}"
        assert site['url'] not in urls, f"Duplicate URL: {site['url']}"
        assert site['category'] in {c['id'] for c in categories}
        assert urlparse(site['url']).scheme == 'https', site['url']
        ids.add(site['id']); urls.add(site['url'])
    links, sections = [], []
    for category in categories:
        items = [s for s in sites if s['category'] == category['id']]
        cid, name = category['id'], category['name']
        group_attr = f' data-group="{esc(category["group"])}"' if 'group' in category else ''
        links.append(f'<a class="category-link" href="#{cid}" data-category="{cid}"{group_attr}>{icon(category["icon"])}<span>{esc(name)}</span><span class="nav-count">{len(items)}</span></a>')
        cards = []
        for site in items:
            domain = urlparse(site['url']).netloc.removeprefix('www.')
            search = ' '.join([site['name'], site.get('name_en',''), domain, cid, name, category.get('name_en',''), site['description'], site.get('description_en',''), *site['tags'], *site.get('tags_en',[])]).lower()
            tags = ''.join(f'<span{bilingual(tag, site.get("tags_en",[])[i] if i < len(site.get("tags_en",[])) else None)}>{esc(tag)}</span>' for i, tag in enumerate(site['tags']))
            label = f' data-label-zh="打开{esc(site["name"])}（新标签页）" data-label-en="Open {esc(site["name_en"])} in a new tab"' if site.get('name_en') else ''
            cards.append(f'''<article class="movie-card" data-site="{site['id']}" data-search="{esc(search)}">
              <a class="movie-card-link" href="{esc(site['url'])}" target="_blank" rel="{outbound_rel(site['url'])}" aria-label="打开{esc(site['name'])}（新标签页）"{label}><div class="movie-card-heading">{movie_mark(site, 'site-mark')}<div><h3{bilingual(site['name'], site.get('name_en'))}>{esc(site['name'])}</h3><span class="site-domain">{esc(domain)}</span></div>{icon('external')}</div><p title="{esc(site['description'])}"{bilingual(site['description'], site.get('description_en'))}>{esc(site['description'])}</p><div class="site-tags">{tags}</div></a>
              <button class="favorite-button" type="button" data-favorite="{site['id']}" aria-label="收藏{esc(site['name'])}" aria-pressed="false" title="收藏{esc(site['name'])}">{icon('heart')}</button>
            </article>''')
        sections.append(f'''<section class="movie-category category-{cid}" id="{cid}" data-section="{cid}"{group_attr} aria-labelledby="heading-{cid}"><div class="movie-section-heading"><div>{icon(category['icon'])}<h2 id="heading-{cid}">{esc(name)}</h2><span class="section-count">{len(items)}</span></div><p>{esc(category['description'])}</p></div><div class="movie-grid">{''.join(cards)}</div></section>''')
    graph = directory_graph(data, page_file, page_title, breadcrumb_name, list_name, summary_suffix)
    tokens = {'site_count':str(len(sites)), 'category_count':str(len(categories)), 'updated':data['updated'], 'structured_data':jsonld(graph), 'category_links':''.join(links), 'catalog':'\n'.join(sections), 'navigation':navigation(page_file)}
    tokens.update({f'{key}_icon': icon(key) for key in ICONS})
    tokens['arrow'] = icon('arrow')
    tokens.update(extra_tokens or {})
    template = (ROOT/'scripts/templates'/template_file).read_text()
    for key, value in tokens.items():
        template = template.replace('{{'+key+'}}', value)
    assert not re.search(r'\{\{\w+\}\}', template), 'Unresolved template token'
    return finish_page(template, page_file)


def overview_sections():
    sections = json.loads((ROOT/'scripts/templates/directory.json').read_text())
    # Explicit site assignments take precedence in mixed categories such as comics.
    categories, overrides = {}, {}
    seen_urls = set()
    for section in sections:
        for group in section['groups']:
            group['entries'] = []
            for site in group.get('links', []):
                url = site['url']
                assert urlparse(url).scheme == 'https' and urlparse(url).hostname, url
                assert url not in seen_urls, f'Duplicate directory entry: {url}'
                seen_urls.add(url)
                group['entries'].append(site)
            for key, index in [('categories', categories), ('sites', overrides)]:
                for selector in group.get(key, []):
                    assert selector not in index, f'Duplicate directory assignment: {selector}'
                    index[selector] = group

    for source in ('movies', 'reading', 'music', 'stocks', 'magnets', 'pans'):
        data = json.loads((SITE/(source+'.json')).read_text())
        for site in data['sites']:
            category = source+'.'+site['category']
            key = source+'.'+site['id']
            group = overrides.pop(key, None) or categories.get(category)
            assert group, f'Unclassified directory entry: {key} ({category})'
            if site['url'] not in seen_urls:
                seen_urls.add(site['url'])
                group['entries'].append(site)
    assert not overrides, f'Unknown directory entries: {list(overrides)}'
    # Stable grouping keeps the original order within each region and leaves the guides alone.
    for section in sections:
        for group in section['groups']:
            international = set(group.get('international', []))
            if international:
                entries = group['entries']
                missing = international.difference(site['id'] for site in entries)
                assert not missing, f'Unknown international entries in {group["name"]}: {missing}'
                entries.sort(key=lambda site: site['id'] in international)
    return [s for s in sections if s.get('enabled', True) and any(g['entries'] for g in s['groups'])]


def build_overview():
    sections = overview_sections()
    sites = [s for section in sections for group in section['groups'] for s in group['entries']]
    graph = directory_graph({'sites':sites, 'categories':sections, 'updated':'2026-12-29'},
                            'directory.html', 'Soulo 网站导航', '网站导航', '网站目录', '网站入口')

    def text(zh, en):
        return f'<span{bilingual(zh, en)}>{esc(zh)}</span>'

    def category_link(cid, zh, en, symbol, count):
        return (f'<a href="#{cid}" data-filter="{cid}">{icon(symbol)}{text(zh, en)}'
                f'<small>{count}</small></a>')

    links = [category_link('all', '全部', 'All', 'grid', len(sites))]
    content = []
    for section in sections:
        cid = section['id']
        count = sum(len(g['entries']) for g in section['groups'])
        links.append(category_link(cid, section['name'], section['en'], section['icon'], count))
        content.append(f'<section id="{cid}" class="directory-section" aria-labelledby="title-{cid}">'
                       f'<h2 class="section-title" id="title-{cid}">{icon(section["icon"])}{text(section["name"], section["en"])}</h2>')
        for group in section['groups']:
            if not group['entries']:
                continue
            content.append(f'<div class="site-group"><h3>{text(group["name"], group["en"])}</h3><ul>')
            for site in group['entries']:
                domain = urlparse(site['url']).netloc.removeprefix('www.')
                name = text(site['name'], site.get('name_en',site['name']))
                content.append(f'<li><a href="{esc(site["url"])}" target="_blank" rel="{outbound_rel(site["url"])}">'
                               f'{movie_mark(site, "directory-icon")}<span class="site-title">{name}<small>{esc(domain)}</small></span>{icon("external")}</a></li>')
            content.append('</ul></div>')
        content.append('</section>')
    tokens = {'navigation': navigation('directory.html'), 'structured_data': jsonld(graph),
              'category_links': ''.join(links), 'catalog': '\n'.join(content)}
    template = (ROOT/'scripts/templates/directory.html').read_text()
    for key, value in tokens.items():
        template = template.replace('{{'+key+'}}', value)
    return finish_page(template, 'directory.html')


def build_movies():
    data = json.loads((SITE/'movies.json').read_text())
    return build_directory(data, 'movies.html', 'movies.html', 'Soulo 影视导航', '影视导航', '影视网站目录', '影视网站入口，涵盖电影、剧集、动漫与影评')


def build_extensions():
    data = json.loads((SITE/'extensions.json').read_text())
    chrome = '<svg class="store-logo" viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="11" fill="#db4437"/><path d="M12 12H23a11 11 0 0 1-16.5 9.5Z" fill="#0f9d58"/><path d="m12 12-5.5 9.5A11 11 0 0 1 2.5 6.5Z" fill="#f4b400"/><circle cx="12" cy="12" r="5" fill="#4285f4" stroke="white" stroke-width="1.5"/></svg>'
    edge = '<svg class="store-logo" viewBox="0 0 24 24" aria-hidden="true"><path d="M22 15c-1 6-8 9-14 6-5-2-7-7-5-12 0 6 9 6 13 5 4-1 7-3 6 1Z" fill="#159c8b"/><path d="M3 15C-1 7 5 1 12 1c7 0 11 5 11 10 0 4-4 7-8 6 6-4 2-9-3-8-4 0-6 3-6 5 0 2 1 3 3 4-3 0-5-1-6-3Z" fill="#168bd2"/><path d="M11 9c6-1 9 4 4 8-3 1-7 0-8-2-2-3 0-6 4-6Z" fill="#0864b4"/></svg>'
    firefox = '<svg class="store-logo" viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="13" r="9" fill="#6931bb"/><path fill="#ff7617" d="M3 6c-1 5 5 3 7 6l-3 1c2 6 11 4 10-2-1-4-6-5-3-11 0 4 9 6 9 13a11 11 0 1 1-20-7Z"/><path fill="#ffbf35" d="M14 0c0 5 10 7 8 15-1-7-10-8-8-15Z"/></svg>'
    stores = {'chrome': ('Chrome', chrome), 'edge': ('Edge', edge), 'firefox': ('Firefox', firefox), 'soulo': ('Soulo', '')}
    cards = []
    assert len({item['id'] for item in data['extensions']}) == len(data['extensions'])
    assert len({item['url'] for item in data['extensions']}) == len(data['extensions'])
    for item in data['extensions']:
        is_download = item['store'] == 'soulo'
        if is_download:
            assert item['url'].startswith('downloads/') and item['url'].endswith('.zip')
            assert (SITE/item['url']).is_file()
        else:
            url = urlparse(item['url'])
            assert url.scheme == 'https' and url.hostname in {
                'chrome': {'chromewebstore.google.com', 'chrome.google.com'},
                'edge': {'microsoftedge.microsoft.com'}, 'firefox': {'addons.mozilla.org'}
            }[item['store']]
            if item['store'] == 'firefox':
                assert re.fullmatch(r'/firefox/addon/[a-z0-9_-]+/', url.path)
        assert len(item['tested']) == len(item['tested_en']) > 0
        assert (SITE/item['icon']).is_file()
        name, en = item['name'], item.get('name_en', item['name'])
        soulo_version = item.get('souloVersion', data['souloVersion'])
        store_label, logo = stores[item['store']]
        deep_link = 'soulo://install-extension?url=' + quote(urljoin(BASE, item['url']), safe='')
        install = f'<a class="catalog-button primary" href="{esc(deep_link)}" data-install-extension="{esc(item["id"])}"{bilingual("在 Soulo 中安装", "Install in Soulo")}>在 Soulo 中安装</a>'
        if is_download:
            secondary = f'<a class="catalog-button" href="{esc(item["url"])}" download{bilingual("下载 ZIP", "Download ZIP")}>下载 ZIP</a>'
        else:
            secondary = f'<a class="catalog-button" href="{esc(item["url"])}" target="_blank" rel="{outbound_rel(item["url"])}"{bilingual("官方商店", "Official store")}>官方商店</a>'
        checks = ''.join(f'<li{bilingual(zh, en)}>{esc(zh)}</li>' for zh, en in zip(item['tested'], item['tested_en']))
        cards.append(f'''<article class="extension-card" id="{esc(item['id'])}">
          <div class="extension-identity"><img class="extension-logo" src="{esc(item['icon'])}" width="44" height="44" alt="" /><div><div class="extension-heading"><h2{bilingual(name, en)}>{esc(name)}</h2><span class="extension-source" title="{esc(item['storeName'])}" aria-label="{esc(item['storeName'])}">{logo}<span>{store_label}</span></span></div><p class="extension-subtitle"{bilingual(item['subtitle'], item['subtitle_en'])}>{esc(item['subtitle'])}</p></div></div>
          <p class="extension-description"{bilingual(item['description'], item['description_en'])}>{esc(item['description'])}</p>
          <details class="extension-checks">
            <summary><span{bilingual("实测功能", "Tested features")}>实测功能</span><span class="extension-version">v{esc(item['version'])} · Soulo {esc(soulo_version)}</span></summary>
            <ul class="extension-tested" aria-label="已验证功能"{label_language('已验证功能', 'Tested features')}>{checks}</ul>
          </details>
          <p class="extension-note"{bilingual(item['note'], item['note_en'])}>{esc(item['note'])}</p>
          <div class="extension-actions">{install}{secondary}</div>
        </article>''')
    description = '查看在 Soulo 实测的浏览器扩展、验证版本和功能范围，以及对应的商店或下载入口。'
    graph = {'@context': 'https://schema.org', '@graph': [
        {'@type': 'CollectionPage', '@id': BASE+'extensions.html#webpage', 'url': BASE+'extensions.html', 'name': 'Soulo 扩展', 'description': description, 'inLanguage': ['zh-CN', 'en'], 'dateModified': data['updated']},
        {'@type': 'ItemList', 'name': '已验证的 Soulo 扩展', 'numberOfItems': len(data['extensions']), 'itemListElement': [
            {'@type': 'ListItem', 'position': i+1, 'item': {'@type': 'SoftwareApplication', 'name': item['name'], 'url': urljoin(BASE,item['url']), 'softwareVersion': item['version'], 'applicationCategory': 'BrowserApplication'}}
            for i, item in enumerate(data['extensions'])]}
    ]}
    tokens = {'kind':'extensions', 'page_title':'Soulo 扩展 - 已验证的手机浏览器扩展', 'page_description':description,
              'structured_data':jsonld(graph), 'page_locales':jsonld({'zh':{'page.title':'Soulo 扩展 - 已验证的手机浏览器扩展','page.description':description}, 'en':{'page.title':'Soulo Extensions - Tested mobile browser extensions','page.description':'Find extensions tested in Soulo, see which features were verified, and find their store or download links.'}, 'categories':{}}),
              'navigation':navigation('extensions.html'), 'catalog':'\n'.join(cards)}
    template = (ROOT/'scripts/templates/extensions.html').read_text()
    for key, value in tokens.items(): template = template.replace('{{'+key+'}}', value)
    assert not re.search(r'\{\{\w+\}\}', template), 'Unresolved extension template token'
    return finish_page(template, 'extensions.html')


def build_custom_market():
    description = '浏览用户投稿、经人工审核上架的 Soulo 首页、新标签页、小组件、搜索平台、用户脚本与浏览器扩展，在 Soulo 中预览权限并一键安装。'
    description_en = 'Browse user-created Home pages, New Tab pages, Widgets, Search Platforms, User Scripts and Browser Extensions reviewed by hand and installed natively in Soulo.'
    title, title_en = 'Soulo 自定义市场 - 首页、小组件、搜索平台与脚本扩展', 'Soulo Custom Market - Home Pages, Widgets, Search Platforms & Extensions'
    graph = {'@context': 'https://schema.org', '@graph': [
        {'@type': 'CollectionPage', '@id': BASE+'custom-market.html#webpage', 'url': BASE+'custom-market.html', 'name': 'Soulo 自定义市场', 'description': description, 'inLanguage': ['zh-CN', 'en'], 'isPartOf': {'@id': BASE+'#website'}},
        {'@type': 'BreadcrumbList', '@id': BASE+'custom-market.html#breadcrumb', 'itemListElement': [{'@type': 'ListItem', 'position': 1, 'name': 'Soulo', 'item': BASE}, {'@type': 'ListItem', 'position': 2, 'name': 'Soulo 自定义市场', 'item': BASE+'custom-market.html'}]}
    ]}
    sources = json.loads((SITE/'sources.json').read_text())
    domains = sorted({urlparse(source['url']).netloc.removeprefix('www.') for source in sources['sources']})
    source_icons = {domain: path for domain in domains if (path := search_source_icon(domain))}
    category_icons = {category['id']: icon(category['icon']) for category in sources['categories']}
    tokens = {'kind': 'custom-market', 'page_title': title, 'page_description': description,
              'structured_data': jsonld(graph),
              'page_locales': jsonld({'zh': {'page.title': title, 'page.description': description}, 'en': {'page.title': title_en, 'page.description': description_en}, 'categories': {}}),
              'market_platform_icons': jsonld({'sources': source_icons, 'categories': category_icons}),
              'navigation': navigation('custom-market.html')}
    template = (ROOT/'scripts/templates/custom-market.html').read_text()
    for key, value in tokens.items(): template = template.replace('{{'+key+'}}', value)
    assert not re.search(r'\{\{\w+\}\}', template), 'Unresolved custom market template token'
    return finish_page(template, 'custom-market.html')


def build_resources():
    magnets, pans = (json.loads((SITE/file).read_text()) for file in ('magnets.json', 'pans.json'))
    categories = [
        {**category, 'group': group, 'id': 'cloud-engine' if group == 'cloud' and category['id'] == 'engine' else category['id']}
        for group, directory in [('cloud', pans), ('magnet', magnets)]
        for category in directory['categories']
    ]
    sites = {site['url']: site for site in magnets['sites']}
    aliases = {}
    for site in pans['sites']:
        if existing := sites.get(site['url']):
            aliases[site['id']] = existing['id']
            existing['description'] += site['description']
            existing['tags'] = list(dict.fromkeys([*existing['tags'], *site['tags']]))
            continue
        if site['category'] == 'engine':
            site['category'] = 'cloud-engine'
        sites[site['url']] = site
    filters = [('all', '全部', 'All', 'grid'), ('cloud', '网盘', 'Cloud', 'cloud'), ('magnet', '磁力', 'Magnets', 'magnet')]
    buttons = ''.join(f'<button type="button" data-resource-group="{key}" aria-pressed="{str(key == "all").lower()}">{icon(mark)}<span{bilingual(zh, en)}>{zh}</span></button>' for key, zh, en, mark in filters)
    category_order = {category['id']: i for i, category in enumerate(categories)}
    data = {'updated': max(magnets['updated'], pans['updated']), 'categories': categories,
            'sites': sorted(sites.values(), key=lambda site: category_order[site['category']])}
    return build_search_directory(
        data, 'resources', '资源搜索', 'Resource Search',
        '网盘、磁力与 BT 种子搜索', 'Cloud Drives, Magnets & Torrents',
        '查找影视网盘、学习资料、磁力搜索引擎和 BT 种子站入口，支持分类筛选与收藏。',
        'Browse cloud drive directories, magnet search engines, and torrent sites.',
        '试试网站名称、域名，或“DHT”“夸克”等关键词。',
        'Try a site name, domain, or a keyword such as DHT or Quark.',
        groups=f'<div class="directory-tabs resource-types" role="group" aria-label="资源类型"{label_language("资源类型", "Resource type")}>{buttons}</div>',
        favorites=f' data-legacy-favorites="soulo-magnet-favorites soulo-pan-favorites" data-favorite-aliases="{esc(jsonld(aliases))}"',
    )


def label_language(zh, en):
    return f' data-label-zh="{esc(zh)}" data-label-en="{esc(en)}"'


def build_search_directory(data, kind, name, name_en, subtitle, subtitle_en, description, description_en,
                           empty, empty_en, groups='', favorites=''):
    zh = {
        'page.title': f'{name} - {subtitle} | Soulo', 'page.description': description,
        'directory.name': name, 'directory.total': '共 {count} 个网站',
        'directory.search': '搜索网站、域名或关键词',
        'directory.emptyDescription': empty, 'directory.emptyFavorites': '点击卡片上的爱心，收藏常用网站。',
    }
    en = {
        'page.title': f'{name_en} - {subtitle_en} | Soulo', 'page.description': description_en,
        'directory.name': name_en, 'directory.total': '{count} websites',
        'directory.search': 'Search sites, domains, or keywords',
        'directory.emptyDescription': empty_en, 'directory.emptyFavoritesTitle': 'Save your go-to sites here',
        'directory.emptyFavorites': 'Use the heart button on a card to save a website.',
    }
    locales = {'zh': zh, 'en': en, 'categories': {
        c['id']: {'zh': [c['name'], c['description']], 'en': [c['name_en'], c['description_en']]}
        for c in data['categories']
    }}
    tokens = {
        'kind': kind, 'page_title': esc(zh['page.title']), 'page_description': esc(description),
        'description_en': esc(description_en), 'directory_name': name, 'page_locales': jsonld(locales),
        'resource_groups': groups, 'legacy_favorites': favorites,
        'all_sites_button': '' if groups else f'<button id="show-all" type="button" aria-pressed="true"><span{bilingual("全部网站", "All sites")}>全部网站</span></button>',
    }
    return build_directory(data, 'search-directory.html', kind+'.html', 'Soulo '+name, name, name+'目录', subtitle+'网站入口', tokens)


def build_stocks():
    data = json.loads((SITE/'stocks.json').read_text())
    return build_search_directory(
        data, 'stocks', '股票导航', 'Stocks',
        '行情、复盘与公共数据', 'Market Quotes, Reviews & Public Data',
        '从牛盘盘开始，查 A 股与全球市场行情、复盘资料和公共统计数据。',
        'Start with 牛盘盘 for A-share market reviews, then explore global quotes and public statistics.',
        '试试网站名称、域名，或“A 股”“宏观数据”等关键词。',
        'Try a site name, domain, or a keyword such as US stocks or economic data.',
    )


def build_content_directory(kind):
    data = json.loads((SITE/(kind+'.json')).read_text())
    reading = kind == 'reading'
    name = '阅读导航' if reading else '音乐资源'
    name_en = 'Reading' if reading else 'Music'
    description = f'Soulo 阅读导航整理 {len(data["sites"])} 个阅读入口，涵盖漫画、电子书、找书搜索、古籍与公开书库和阅读工具，支持分类、搜索和本地收藏。' if reading else f'Soulo 音乐资源整理 {len(data["sites"])} 个音乐搜索、无损资源、数字专辑与配乐音效入口，包括歌曲宝、HiFiBa 和 Bandcamp，支持分类、搜索和本地收藏。'
    en_description = 'Find comics, eBook collections, book search engines, open libraries, and reading tools.' if reading else 'Find songs, lossless editions, downloadable albums, and background music.'
    zh = {
        'page.title': f'{name} - '+('漫画、电子书与找书搜索' if reading else '音乐搜索、无损下载与配乐')+' | Soulo',
        'page.description': description,
        'directory.name': name, 'directory.skip': '跳到'+name+'目录',
        'directory.heroTitle': '想读的书，<br />从这里找。' if reading else '想听的歌，<br />在这里找。',
        'directory.heroDesc': '查找漫画、电子书和公开馆藏，也可以浏览常用阅读工具。' if reading else '找歌、无损音乐、专辑与配乐。<br />把常用的音乐检索和下载入口收在一起。',
        'directory.browse': '浏览目录', 'directory.search': '搜索网站、域名或资源类型',
        'directory.all': '全部网站', 'directory.favorites': '我的收藏', 'directory.categories': '全部分类',
        'directory.reset': '查看全部',
        'directory.total': '共 {count} 个阅读网站' if reading else '共 {count} 个音乐网站',
        'directory.emptyFavorites': '点击网站卡片上的爱心，建立自己的阅读收藏夹。' if reading else '点击网站卡片上的爱心，建立自己的音乐收藏夹。',
        'directory.emptyDescription': '试试网站名称、域名，或“漫画”“EPUB”“古籍”等关键词。' if reading else '试试网站名称、域名，或“无损”“MP3”“配乐”等关键词。',
        'directory.toolsPrompt': '还有文件需要处理？', 'directory.toolsLink': '打开在线工具',
        'directory.aboutTitle': '收藏你常用的阅读网站' if reading else '把找歌和下载入口，放在顺手的地方。',
        'directory.about': '按用途浏览漫画、电子书库、找书搜索与阅读工具。点击爱心保存常用入口，收藏保存在当前浏览器。' if reading else '从音乐检索、无损资源到专辑和配乐，按用途浏览并前往对应网站。点击爱心保存常用入口，收藏保存在当前浏览器。',
        'directory.faqTitle': '如何保存常用入口？',
        'directory.faq': '点击卡片上的爱心即可收藏，在“我的收藏”中查看。收藏只保存在当前浏览器，清除网站数据后会丢失。',
    }
    en = {
        'page.title': ('Reading Directory - Comics, eBooks & Book Search' if reading else 'Music Resources - Search, Lossless Downloads & Soundtracks')+' | Soulo',
        'page.description': en_description,
        'directory.name': name_en, 'directory.skip': 'Skip to the '+name_en.lower()+' directory',
        'directory.heroTitle': 'Find the book<br />you want to read.' if reading else 'Find the music<br />you want to hear.',
        'directory.heroDesc': 'Find comics, eBooks, open collections, and reading tools.' if reading else 'Song search, lossless music, albums, and soundtracks.<br />Keep your favorite music resources together.',
        'directory.browse': 'Browse directory', 'directory.search': 'Search websites, domains, or resource types',
        'directory.all': 'All websites', 'directory.favorites': 'My favorites', 'directory.categories': 'All categories',
        'directory.reset': 'View all',
        'directory.total': '{count} reading websites' if reading else '{count} music & audio websites',
        'directory.emptyFavoritesTitle': 'Save your go-to reading sites here' if reading else 'Save your go-to music sites here',
        'directory.emptyFavorites': 'Use the heart icon on a card to build your reading list.' if reading else 'Use the heart icon on a card to build your listening list.',
        'directory.emptyDescription': 'Try a website name, domain, or keywords like Comics, EPUB, or Classics.' if reading else 'Try a website name, domain, or keywords like Lossless, MP3, or Soundtracks.',
        'directory.toolsPrompt': 'Need to work with files?', 'directory.toolsLink': 'Open online tools',
        'directory.aboutTitle': 'Save your favorite reading sites' if reading else 'Keep music search and downloads close.',
        'directory.about': 'Browse comics, eBook collections, book search engines, and reading tools. Use the heart to save your favorite resources in this browser.' if reading else 'Browse song search, lossless collections, albums, and soundtracks by purpose. Use the heart to save your favorite resources in this browser.',
        'directory.faqTitle': 'How do I save a website?',
        'directory.faq': 'Use the heart button on a card, then open My favorites. Favorites are stored in this browser and are removed when website data is cleared.',
    }
    locales = {'zh':zh, 'en':en, 'categories':{c['id']:{'zh':[c['name'], c['description']], 'en':[c['name_en'], c['description_en']]} for c in data['categories']}}
    artwork = '<svg viewBox="0 0 400 280" fill="none"><circle cx="204" cy="140" r="108" fill="currentColor" opacity=".1"/><path d="M115 152v-28a89 89 0 0 1 178 0v28" stroke="currentColor" stroke-width="14" stroke-linecap="round"/><rect x="102" y="140" width="43" height="77" rx="18" fill="var(--surface)" stroke="currentColor" stroke-width="3"/><rect x="263" y="140" width="43" height="77" rx="18" fill="var(--surface)" stroke="currentColor" stroke-width="3"/><path d="M174 130v29m20-48v65m20-56v47m20-30v17" stroke="currentColor" stroke-width="6" stroke-linecap="round"/></svg>'
    if reading:
        artwork = '<img class="app-illustration" src="images/web/illustration-reading.webp" width="720" height="480" loading="lazy" decoding="async" alt="" />'
    extra = {'kind':kind, 'page_title':esc(zh['page.title']), 'page_description':esc(description), 'directory_name':name, 'hero_title':zh['directory.heroTitle'], 'hero_description':zh['directory.heroDesc'], 'artwork':artwork, 'page_locales':jsonld(locales), 'favorites_key':f'soulo-{kind}-favorites', 'about_title':zh['directory.aboutTitle'], 'about_description':zh['directory.about'], 'faq_title':zh['directory.faqTitle'], 'faq_description':zh['directory.faq']}
    summary = '阅读入口，涵盖漫画、电子书、找书搜索、古籍与阅读工具' if reading else '音乐资源入口，涵盖歌曲检索、无损资源、数字专辑与配乐音效'
    return build_directory(data, 'content-directory.html', kind+'.html', 'Soulo '+name, name, name+'目录', summary, extra)


def search_source_icon(domain):
    candidates = [f'images/source-icons/{domain}.png', *(f'favicons/{domain}.{ext}' for ext in ['png', 'ico'])]
    path = next((path for path in candidates if (SITE/path).is_file()), SOURCE_ICONS.get(domain))
    # This cached ICO is a solid white placeholder.
    return path if path != 'favicons/pianbs.com.ico' else None


def build_sources():
    data = json.loads((SITE/'sources.json').read_text())
    entries, categories = data['sources'], data['categories']
    category_ids = {c['id'] for c in categories}
    assert len(entries) == len({s['url'] for s in entries}), 'Duplicate source URL'
    assert all(s['category'] in category_ids and '%@' in s['url'] for s in entries)
    sections, links = [], []
    for category in categories:
        cid, name = category['id'], category['name']
        items = [(i, source) for i, source in enumerate(entries) if source['category'] == cid]
        links.append(f'<a class="source-category-link" href="#category-{cid}" data-source-category="{cid}">{icon(category["icon"])}<span>{esc(name)}</span><span class="source-nav-count">{len(items)}</span></a>')
        cards = []
        for index, source in items:
            n, u = source['name'], source['url']
            domain = urlparse(u).netloc.removeprefix('www.')
            local_icon = search_source_icon(domain)
            words = re.findall(r'[A-Za-z]+', n)
            mark = ''.join(word[0] for word in words[:2]).upper() if words else n[0]
            if local_icon:
                assert (SITE/local_icon).is_file(), f'Missing source icon: {local_icon}'
                avatar_tag = f'<span class="source-avatar has-icon" aria-hidden="true" style="--site-logo:url(\'{esc(local_icon)}\')"><span class="source-fallback">{esc(mark)}</span><img src="{esc(local_icon)}" width="18" height="18" alt="" loading="lazy" decoding="async" /></span>'
            else:
                avatar_tag = f'<span class="source-avatar" aria-hidden="true">{esc(mark)}</span>'
            cards.append(f'''<article class="source-card" data-index="{index}" data-search="{esc(f'{n} {domain} {cid} {name}'.lower())}"><a class="source-card-link" href="{esc(u.replace('%@',quote('Soulo')))}" target="_blank" rel="{outbound_rel(u)}" aria-label="预览{esc(n)}的搜索（新标签页）" title="{esc(n)} · {esc(domain)}">{avatar_tag}<div class="source-info"><h3 class="source-name">{esc(n)}</h3><span class="source-domain">{esc(domain)}</span></div></a><button class="source-copy" type="button" aria-label="复制{esc(n)}的配置" title="复制{esc(n)}">{icon('copy')}</button></article>''')
        sections.append(f'''<section class="source-category" id="category-{cid}" data-category="{cid}" aria-labelledby="heading-{cid}"><div class="category-head"><div><h2 id="heading-{cid}">{icon(category['icon'])}<em class="category-title-text">{esc(name)}</em><span class="category-count">{len(items)}</span></h2><p class="category-desc">{esc(category['description'])}</p></div><button class="category-copy" type="button" aria-label="复制{esc(name)}分类的可见搜索源">{icon('copy')}<em class="category-copy-text">复制</em></button></div><div class="source-grid">{''.join(cards)}</div></section>''')
    graph = {'@context':'https://schema.org','@graph':[
        {'@type':'CollectionPage','@id':BASE+'sources.html#webpage','url':BASE+'sources.html','name':'Soulo 搜索源目录','inLanguage':'zh-CN','isPartOf':{'@id':BASE+'#website'},'mainEntity':{'@id':BASE+'sources.html#catalog'},'breadcrumb':{'@id':BASE+'sources.html#breadcrumb'}},
        {'@type':'BreadcrumbList','@id':BASE+'sources.html#breadcrumb','itemListElement':[{'@type':'ListItem','position':1,'name':'Soulo','item':BASE},{'@type':'ListItem','position':2,'name':'搜索源','item':BASE+'sources.html'}]},
        {'@type':'ItemList','@id':BASE+'sources.html#catalog','name':'可导入的搜索源','numberOfItems':len(entries),'itemListElement':[{'@type':'ListItem','position':i+1,'name':s['name'],'url':s['url'].replace('%@','Soulo')} for i,s in enumerate(entries)]}
    ]}
    tokens = {'source_count':str(len(entries)), 'category_count':str(len(categories)), 'structured_data':jsonld(graph), 'source_data':jsonld(data), 'category_links':''.join(links), 'catalog':'\n'.join(sections), 'navigation':navigation('sources.html')}
    tokens.update({f'{key}_icon':icon(key) for key in ICONS})
    template = (ROOT/'scripts/templates/sources.html').read_text()
    for key, value in tokens.items():
        template = template.replace('{{'+key+'}}', value)
    assert not re.search(r'\{\{\w+\}\}', template), 'Unresolved source template token'
    return finish_page(template, 'sources.html')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    changed = []
    pages = [('directory.html', build_overview()), ('movies.html', build_movies()), ('extensions.html', build_extensions()), ('custom-market.html', build_custom_market()), ('resources.html', build_resources()), ('stocks.html', build_stocks()), ('reading.html', build_content_directory('reading')), ('music.html', build_content_directory('music')), ('sources.html', build_sources())]
    redirect = (ROOT/'scripts/templates/directory-redirect.html').read_text()
    pages.extend((file, redirect) for file in ('magnets.html', 'pans.html'))
    pages.extend((file, build_existing_page(file)) for file in ('index.html', 'privacy.html', 'market-publish.html', 'market-submissions.html'))
    pages.append(('market-admin.html', version_assets((SITE/'market-admin.html').read_text())))
    for file, content in pages:
        target = SITE/file
        if not target.exists() or target.read_text() != content:
            changed.append(file)
            if not args.check:
                target.write_text(content)
    if args.check and changed:
        parser.exit(1, 'Out of date: '+', '.join(changed)+'. Run python3 scripts/build_website.py\n')
    print('Website directories are up to date.' if args.check else 'Built crawlable directories, redirects, and shared navigation.')


if __name__ == '__main__':
    main()
