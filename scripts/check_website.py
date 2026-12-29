#!/usr/bin/env python3
"""Check static SEO, structured data, directory consistency and local links."""
from collections import Counter
from datetime import date
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote, urljoin, urlparse
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT/'website'
BASE = 'https://soulo.dkluge.com/'
PAGES = ['index.html', 'custom-market.html', 'directory.html', 'sources.html', 'movies.html', 'resources.html', 'stocks.html', 'reading.html', 'music.html', 'privacy.html', 'extensions.html']
LEGACY_PAGES = {'movies.html', 'resources.html', 'stocks.html', 'reading.html', 'music.html'}
PUBLIC_PAGES = set(PAGES) - LEGACY_PAGES


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.tags = []
        self.schema = []
        self.current_schema = None
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        self.tags.append((tag, attrs))
        if tag == 'script' and attrs.get('type') == 'application/ld+json':
            self.current_schema = ''

    def handle_data(self, data):
        if self.current_schema is not None:
            self.current_schema += data

    def handle_endtag(self, tag):
        if tag == 'script' and self.current_schema is not None:
            self.schema.append(json.loads(self.current_schema))
            self.current_schema = None


def check():
    subprocess.run([sys.executable, str(ROOT/'scripts/build_website.py'), '--check'], check=True)
    pages = {}
    for file in PAGES:
        text = (SITE/file).read_text()
        page = Page(text)
        pages[file] = page
        footer = Page(text.split('<footer', 1)[1].split('</footer>', 1)[0])
        for brand in ('weishu', 'litiva'):
            address = f'https://{brand}.dkluge.com/'
            links = [a for t, a in footer.tags if t == 'a' and a.get('href') == address]
            assert len(links) == 1 and links[0].get('data-i18n') == brand, (file, brand)
            assert links[0].get('target') == '_blank' and links[0].get('rel') == 'noopener noreferrer'
        metas = {a.get('name', a.get('property')): a.get('content') for t,a in page.tags if t == 'meta'}
        links = {a.get('rel'):a.get('href') for t,a in page.tags if t == 'link'}
        expected = BASE + ('' if file == 'index.html' else file)
        assert links['canonical'] == expected, (file, 'canonical')
        assert metas['description'] and len(metas['description']) >= 30, (file, 'description')
        assert 'noindex' not in metas['robots'] and 'index' in metas['robots']
        for field in ['og:title','og:description','og:image','og:image:alt','og:locale','twitter:card','twitter:title','twitter:description','twitter:image','twitter:image:alt']:
            assert metas.get(field), (file, field)
        assert metas['og:url'] == expected
        assert sum(t == 'title' for t,a in page.tags) == 1
        assert sum(t == 'h1' for t,a in page.tags) == 1
        ids = [a['id'] for t,a in page.tags if a.get('id')]
        assert all(n == 1 for n in Counter(ids).values()), (file, 'duplicate IDs')
        assert page.schema, (file, 'JSON-LD')
        assert all(s.get('@context') == 'https://schema.org' for s in page.schema)
        assert text.count('https://hm.baidu.com/hm.js?bdc8ea6c501e6ff0d7b16dc13b09b991') == 1
        assert links['icon'].startswith('favicon.svg?')
        for tag, attrs in page.tags:
            if tag == 'img':
                assert 'alt' in attrs, (file, 'image alt')
            for attr in ['href','src']:
                value = attrs.get(attr)
                if not value or urlparse(value).scheme or value.startswith('//'):
                    continue
                url = urlparse(value)
                local = SITE/unquote(url.path.lstrip('/')) if url.path.startswith('/') else SITE/unquote(url.path)
                assert local.exists(), (file, value, 'missing local file')
                if not url.path and url.fragment:
                    assert unquote(url.fragment) in ids, (file, value, 'missing anchor')
        print(f'{file}: metadata, JSON-LD, links, headings and analytics OK')

    directories = {name: json.loads((SITE/(name+'.json')).read_text()) for name in ('movies', 'stocks', 'reading', 'music')}
    magnets, pans = (json.loads((SITE/(name+'.json')).read_text()) for name in ('magnets', 'pans'))
    resources = {site['url']: site for site in reversed([*magnets['sites'], *pans['sites']])}
    directories['resources'] = {'sites': list(resources.values()), 'categories': magnets['categories'] + pans['categories']}
    for name, data in directories.items():
        page_name = name+'.html'
        dir_page = pages[page_name]
        cards = [a for t,a in dir_page.tags if 'movie-card' in a.get('class','').split()]
        assert len(cards) == len(data['sites']) == len({s['url'] for s in data['sites']}), (page_name, 'card count or duplicate URL')
        assert {a['data-site'] for a in cards} == {s['id'] for s in data['sites']}, (page_name, 'site IDs')
        links = {a.get('href') for t,a in dir_page.tags if t == 'a'}
        assert {s['url'] for s in data['sites']} <= links, (page_name, 'links')
        card_urls = {a['href'] for t,a in dir_page.tags if t == 'a' and 'movie-card-link' in a.get('class','').split()}
        assert card_urls == {s['url'] for s in data['sites']}, f'{page_name} must match its source data'
        graph = dir_page.schema[0]['@graph']
        directory = next(n for n in graph if n['@type'] == 'ItemList')
        assert directory['numberOfItems'] == len(data['sites'])
        assert {x['item']['url'] for x in directory['itemListElement']} == {s['url'] for s in data['sites']}
        print(f'{page_name}: {len(cards)} sites across {len(data["categories"])} categories OK')
    overview = pages['directory.html']
    directory_main = Page((SITE/'directory.html').read_text().split('<main', 1)[1].split('</main>', 1)[0])
    entries = [a['href'] for t,a in directory_main.tags if t == 'a' and a.get('target') == '_blank']
    expected = {site['url'] for data in directories.values() for site in data['sites']}
    groups = json.loads((ROOT/'scripts/templates/directory.json').read_text())
    expected.update(site['url'] for section in groups for group in section['groups'] for site in group.get('links', []))
    if all(group.get('enabled', True) for group in groups):
        assert set(entries) == expected, 'Missing or extra directory destinations'
    assert len(entries) == len(set(entries)) and set(entries) <= expected
    assert not {'https://www.apple.com/apple-tv-plus', 'https://bgmlist.com/'} & set(entries)
    assert not {'subtitles', 'documentary'} & {c['id'] for c in directories['movies']['categories']}
    listing = next(x for x in overview.schema[0]['@graph'] if x['@type'] == 'ItemList')
    assert listing['numberOfItems'] == len(entries)
    assert [x['item']['url'] for x in listing['itemListElement']] == entries
    print(f'directory.html: {len(entries)} unique destinations and structured data OK')
    source_data = json.loads((SITE/'sources.json').read_text())
    source_cards = [a for t,a in pages['sources.html'].tags if 'source-card' in a.get('class','').split()]
    assert len(source_cards) == len(source_data['sources'])
    assert {int(card['data-index']) for card in source_cards} == set(range(len(source_data['sources'])))
    assert all('%@' in entry['url'] for entry in source_data['sources'])
    for file, page in pages.items():
        assert sum(t == 'header' and 'data-shared-nav' in a for t,a in page.tags) == 1, (file, 'shared navigation')
        assert sum(a.get('id') == 'language-toggle' for t,a in page.tags) == 1
        assert sum(a.get('id') == 'theme-toggle' for t,a in page.tags) == 1
        assert any(t == 'link' and a.get('href','').startswith('navigation.css?') for t,a in page.tags)
        assert sum(t == 'script' and a.get('src','').startswith('navigation.js?') for t,a in page.tags) == (file == 'directory.html')
        assert any(t == 'a' and a.get('href') == 'https://www.dkluge.com/zh/bag' and a.get('target') == '_blank' and 'noopener' in a.get('rel','') for t,a in page.tags)
    assert not any(t == 'a' and a.get('href') == '#features' for t,a in pages['index.html'].tags)
    sitemap = ET.parse(SITE/'sitemap.xml')
    ns = {'s':'http://www.sitemaps.org/schemas/sitemap/0.9'}
    assert {n.text for n in sitemap.findall('s:url/s:loc',ns)} == {BASE + ('' if f == 'index.html' else f) for f in PUBLIC_PAGES}
    for node in sitemap.findall('s:url/s:lastmod', ns):
        assert date.fromisoformat(node.text) <= date.today(), 'Future sitemap date'
    assert 'Sitemap: '+BASE+'sitemap.xml' in (SITE/'robots.txt').read_text()
    for file in ['llms.txt','llms-full.txt']:
        text = (SITE/file).read_text()
        assert all(BASE + ('' if p == 'index.html' else p) in text for p in PUBLIC_PAGES)
        assert not any(BASE + p in text for p in LEGACY_PAGES), (file, 'legacy directory')
    old_urls = {BASE + file for file in LEGACY_PAGES | {'pans.html', 'magnets.html'}}
    for path in SITE.glob('*.html'):
        for tag, attrs in Page(path.read_text()).tags:
            if tag == 'a' and 'href' in attrs:
                dest = urlparse(urljoin(BASE, attrs['href']))
                if dest.scheme in ('http', 'https'):
                    host = (dest.hostname or '').rstrip('.')
                    follows = re.search(r'(?:^|\.)(?:dkluge|niupanpan)\.com$', host)
                    rel = set(attrs.get('rel', '').lower().split())
                    assert ('nofollow' in rel) == (not follows), (path.name, 'outbound rel', attrs['href'])
                    if attrs.get('target') == '_blank':
                        assert {'noopener', 'noreferrer'} <= rel, (path.name, 'new tab rel', attrs['href'])
            if tag == 'a' and urlparse(attrs.get('href', '')).path:
                href = urlparse(urljoin(BASE + path.name, attrs['href']))._replace(query='', fragment='').geturl()
                assert href not in old_urls, (path.name, 'legacy link', href)
    for file in [*PAGES, 'market-publish.html', 'market-submissions.html']:
        nav = (SITE/file).read_text().split('<!-- site-nav:start -->', 1)[1].split('<!-- site-nav:end -->', 1)[0]
        header = Page(nav)
        links = [a['href'] for t, a in header.tags if t == 'a']
        assert len(links) == 3 and links[0] == './' and links[2] == 'directory.html', (file, 'primary links')
        assert re.fullmatch(r'custom-market\.html\?v=[a-f0-9]{8}', links[1]), (file, 'market link')
        assert not any(t in ('details', 'summary') for t, _ in header.tags), (file, 'unexpected dropdown')
    print('Directory data, sitemap and site summaries OK')


if __name__ == '__main__':
    check()
