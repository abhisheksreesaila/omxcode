// MOJOUI_NOTICE (mojoui/hosts/web.py): the host's note before the app, once a tab session. A modal <dialog>: Escape or
// its button closes it; the app runs behind it meanwhile.
(() => {
  const KEY = 'mojoui-notice-seen';
  function open() {
    const d = document.getElementById('mojoui-notice');
    if (!d || d.open || typeof d.showModal !== 'function') return;
    let seen = false;
    try { seen = sessionStorage.getItem(KEY) === '1'; } catch (e) {}
    if (seen) { d.remove(); return; }
    d.addEventListener('close', () => { try { sessionStorage.setItem(KEY, '1'); } catch (e) {} d.remove(); }, { once: true });
    d.showModal();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', open); else open();
})();
