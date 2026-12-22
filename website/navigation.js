(() => {
  'use strict';
  const search = document.getElementById('directory-search');
  if (!search) return;
  const links = [...document.querySelectorAll('.directory-index [data-filter]')];
  const sections = [...document.querySelectorAll('.directory-section')];
  const empty = document.querySelector('.no-results');
  const status = document.getElementById('directory-status');
  const filters = new Map(links.map(link => [link.dataset.filter, link]));
  search.closest('label').hidden = false;

  function render() {
    const id = location.hash.slice(1);
    const selected = filters.has(id) ? id : 'all';
    const words = search.value.toLowerCase().trim().split(/\s+/).filter(Boolean);
    let total = 0;
    let visible = 0;
    for (const section of sections) {
      let matches = 0;
      for (const group of section.querySelectorAll('.site-group')) {
        let count = 0;
        for (const item of group.querySelectorAll('li')) {
          const hit = words.every(word => item.dataset.search.includes(word));
          item.hidden = !hit;
          if (hit) count++;
        }
        group.hidden = count === 0;
        matches += count;
      }
      section.hidden = !matches || (selected !== 'all' && selected !== section.id);
      filters.get(section.id).querySelector('small').textContent = matches;
      total += matches;
      if (!section.hidden) visible += matches;
    }
    filters.get('all').querySelector('small').textContent = total;
    for (const link of links) {
      if (link.dataset.filter === selected) link.setAttribute('aria-current', 'true');
      else link.removeAttribute('aria-current');
    }
    empty.hidden = visible !== 0;
    status.textContent = document.documentElement.lang === 'en'
      ? visible + (visible === 1 ? ' website' : ' websites') : '共 ' + visible + ' 个网站';
  }

  function select(link) {
    if (location.hash !== link.hash) history.pushState(null, '', link.hash);
    render();
    window.scrollTo({top: 0, behavior: 'instant'});
  }

  for (const link of links) {
    link.addEventListener('click', event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button !== 0) return;
      event.preventDefault();
      select(link);
    });
  }
  empty.querySelector('button').addEventListener('click', () => {
    search.value = '';
    select(filters.get('all'));
    search.focus();
  });
  search.addEventListener('input', render);
  window.addEventListener('hashchange', render);
  window.addEventListener('soulo:langchange', render);
  window.addEventListener('pageshow', render);
  render();
})();
