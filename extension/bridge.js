// Runs in the extension's isolated world before spider.js. It keeps the page's collection so the
// popup can close and reopen without losing anything, and tells an open popup about every change.
(() => {
  if (globalThis.__iwc) return;
  const api = globalThis.browser ?? globalThis.chrome;
  const seen = new Set();
  const state = { phase: 'ready', scanned: 0, total: 0, page: location.href, title: document.title, links: [] };
  const snapshot = () => ({ ...state, links: state.links.slice() });
  const notify = () => {
    try { api?.runtime?.sendMessage({ type: 'iwc-update', state: snapshot() })?.catch?.(() => {}); } catch {}
  };
  globalThis.__iwc = state;
  globalThis.__iwcSnapshot = snapshot;
  const add = link => {
    if (seen.has(link.url)) return;
    seen.add(link.url);
    state.links.push({ title: link.title, url: link.url, type: link.type, page: state.page });
  };
  globalThis.__crawlerSend = message => {
    if (['ready', 'late', 'count'].includes(message.kind)) state.total = message.count;
    else if (message.kind === 'progress') state.scanned = message.scanned;
    else if (message.kind === 'complete') state.phase = 'complete';
    else if (message.kind === 'link') add(message);
    else if (message.kind === 'links') { message.links.forEach(add); state.scanned = message.scanned; }
    notify();
  };
})();
