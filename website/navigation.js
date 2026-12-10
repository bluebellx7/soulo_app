(() => {
  'use strict';
  const directory = document.querySelector('[data-shared-nav] .nav-directory');
  if (!directory) return;
  const trigger = directory.querySelector('summary');

  document.addEventListener('pointerdown', event => {
    if (directory.open && !directory.contains(event.target)) directory.open = false;
  });
  directory.addEventListener('focusout', event => {
    if (event.relatedTarget && !directory.contains(event.relatedTarget)) directory.open = false;
  });
  directory.addEventListener('click', event => {
    if (event.target.closest('a')) directory.open = false;
  });
  document.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || !directory.open) return;
    directory.open = false;
    trigger.focus();
    event.preventDefault();
  });
})();
