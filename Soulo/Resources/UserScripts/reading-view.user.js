// ==UserScript==
// @name         Reading View Example
// @namespace    com.dkluge.soulo.examples.reading-view
// @description  Read the current article in a simple, distraction-free dialog.
// @version      1.0.0
// @match        *://*/*
// @grant        GM_registerMenuCommand
// @run-at       document-end
// ==/UserScript==

(() => {
  if (window.top !== window.self) return;
  const chinese = navigator.language.startsWith('zh');
  GM_registerMenuCommand(chinese ? '打开简读' : 'Open reading view', () => {
    const article = document.querySelector('article, main, [role="main"]');
    const paragraphs = [...(article ?? document.body).querySelectorAll('h1,h2,h3,p,blockquote')]
      .map(node => ({ tag: node.localName, text: node.textContent.trim() }))
      .filter(node => node.text.length > 0);
    if (!paragraphs.length) {
      alert(chinese ? '当前网页没有可读的正文。' : 'No readable text was found on this page.');
      return;
    }
    const dialog = document.createElement('dialog');
    dialog.style.cssText = 'box-sizing:border-box;width:min(42rem,92vw);max-height:84vh;padding:1.25rem;border:1px solid #a6a6a6;border-radius:12px;color:CanvasText;background:Canvas;font:1rem/1.65 system-ui';
    const close = document.createElement('button');
    close.type = 'button';
    close.textContent = chinese ? '关闭' : 'Close';
    close.style.cssText = 'position:sticky;top:0;min-height:44px;color:CanvasText;background:Canvas';
    close.addEventListener('click', () => dialog.close());
    dialog.append(close);
    for (const {tag, text} of paragraphs) {
      const node = document.createElement(tag);
      node.textContent = text;
      dialog.append(node);
    }
    dialog.addEventListener('close', () => dialog.remove(), {once:true});
    document.body.append(dialog);
    dialog.showModal();
  });
})();
