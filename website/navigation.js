(() => {
  'use strict';
  const links = [...document.querySelectorAll('.directory-index [data-filter]')];
  const sections = [...document.querySelectorAll('.directory-section')];
  const status = document.getElementById('directory-status');
  const filters = new Map(links.map(link => [link.dataset.filter, link]));

  function render() {
    const id = location.hash.slice(1);
    const selected = filters.get(id) || filters.get('all');
    for (const section of sections) {
      section.hidden = selected.dataset.filter !== 'all' && selected.dataset.filter !== section.id;
    }
    for (const link of links) {
      if (link === selected) link.setAttribute('aria-current', 'true');
      else link.removeAttribute('aria-current');
    }
    const count = selected.querySelector('small').textContent;
    status.textContent = document.documentElement.lang === 'en'
      ? count + (count === '1' ? ' website' : ' websites') : '共 ' + count + ' 个网站';
  }

  for (const link of links) {
    link.addEventListener('click', event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button !== 0) return;
      event.preventDefault();
      if (location.hash !== link.hash) history.pushState(null, '', link.hash);
      render();
      window.scrollTo({top: 0, behavior: 'instant'});
    });
  }
  window.addEventListener('hashchange', render);
  window.addEventListener('soulo:langchange', render);
  window.addEventListener('pageshow', render);
  render();
})();
