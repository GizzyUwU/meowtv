// On-screen debug overlay for the NowTV webview. Keeps a short history in
// localStorage so the last lines survive a webview crash/relaunch.
(function (global) {
  var KEY = '__vislog';
  var el = null;
  function read() {
    try { return JSON.parse(global.localStorage.getItem(KEY) || '[]'); } catch (e) { return []; }
  }
  function write(h) {
    try { global.localStorage.setItem(KEY, JSON.stringify(h)); } catch (e) {}
  }
  function render(h) {
    try {
      if (!el || !el.parentNode) {
        el = global.document.createElement('pre');
        el.id = 'vis-log';
        el.style.cssText = 'position:fixed;left:0;top:0;right:0;max-height:45%;overflow:hidden;' +
          'z-index:2147483647;margin:0;padding:6px;background:rgba(0,0,0,0.78);color:#0f0;' +
          'font:12px/1.35 monospace;white-space:pre-wrap;pointer-events:none;';
        (global.document.body || global.document.documentElement).appendChild(el);
      }
      el.textContent = h.join('\n');
    } catch (e) {}
  }
  function vis(msg) {
    var h = read();
    var t;
    try { t = new Date().toISOString().slice(11, 19); } catch (e) { t = '--:--:--'; }
    h.push(t + ' ' + String(msg).slice(0, 300));
    if (h.length > 24) h = h.slice(-24);
    write(h);
    render(h);
  }
  function clear() { write([]); render([]); }
  global.vis = vis;
  global.visClear = clear;
  try { render(read()); } catch (e) {}
})(this);
