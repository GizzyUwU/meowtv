// stage beacon: proves app.js was fetched AND started executing
(function () {
  try {
    var b = new XMLHttpRequest();
    b.open('GET', '/mark?s=stage4-appjs-top&t=' + Date.now(), true);
    b.send();
  } catch (e) {}
})();
// Dev bridge running inside the Roku webview.
// Handles commands from /dev and captures console + network activity.

var box;
var suppressNextError = false;

var NET_LIMIT = 800;
var netAll = [];
var netBuf = [];
var netTimer = null;
var netEnabled = true;
var seenResources = {};

var LOG_LIMIT = 800;
var logBuf = [];
var logTimer = null;

var DEV_URLS = /(\/__cmd|\/__result|\/__events|\/mark|\/hb|\/__ws)/;
var FRAME_URL = 'https://www.live.bbctvapps.co.uk/tap/iplayer?redirect=true&__devreal=1';

function frame() { return document.getElementById('app-frame'); }
function frameWin() { var f = frame(); return f && f.contentWindow; }
function frameDoc() { var f = frame(); return f && f.contentDocument; }

function clip(v, n) {
  n = n || 4000;
  if (v == null) return '';
  if (typeof v === 'string') return v.slice(0, n);
  try { return JSON.stringify(v).slice(0, n); } catch (e) {}
  try { return String(v).slice(0, n); } catch (e) { return '<unreadable>'; }
}

function keep(u) {
  return netEnabled && !DEV_URLS.test(String(u || ''));
}

function mark(s) {
  try {
    var x = new XMLHttpRequest();
    x.open('GET', '/mark?s=' + encodeURIComponent(s) + '&t=' + Date.now(), false);
    x.send();
  } catch (e) {}
}

function showOverlay(msg) {
  if (!box) {
    box = document.createElement('pre');
    box.style.cssText =
      'position:fixed;left:0;top:0;right:0;bottom:0;margin:0;padding:12px;' +
      'background:rgba(100,0,0,0.95);color:#fff;font:13px/1.4 monospace;' +
      'white-space:pre-wrap;overflow:auto;z-index:2147483647;cursor:pointer';
    box.onclick = function () {
      box.textContent = '';
      box.style.display = 'none';
    };
    document.body.appendChild(box);
  }
  box.style.display = 'block';
  box.textContent += msg + '\n';
}

// ---------- console capture ----------

function queueLog(kind, parts) {
  logBuf.push({
    k: kind,
    a: Array.prototype.slice.call(parts).map(function (x) {
      if (typeof x === 'string') return x;
      return clip(x, 2000);
    }),
    ts: Date.now()
  });
  if (logBuf.length > LOG_LIMIT) logBuf.splice(0, logBuf.length - LOG_LIMIT);
  if (!logTimer) logTimer = setTimeout(flushLogs, 350);
}

function flushLogs() {
  logTimer = null;
  if (!logBuf.length) return;
  var batch = logBuf;
  logBuf = [];
  sendResult({ type: 'batch', logs: batch });
}

(function hookConsole() {
  var kinds = ['log', 'warn', 'error', 'info'];
  kinds.forEach(function (kind) {
    var orig = console[kind];
    if (!orig) return;
    console[kind] = function () {
      queueLog(kind, arguments);
      return orig.apply(console, arguments);
    };
  });
})();

// ---------- network capture ----------

function pushNet(rec) {
  rec.ts = rec.ts || Date.now();
  rec.ctx = rec.ctx || window.__devContext || 'wrapper';
  rec.id = rec.id || ('n' + rec.ts + Math.random().toString(36).slice(2, 7));
  netAll.push(rec);
  if (netAll.length > NET_LIMIT) netAll.splice(0, netAll.length - NET_LIMIT);
  netBuf.push(rec);
  if (netBuf.length >= 8) flushNet();
  else if (!netTimer) netTimer = setTimeout(flushNet, 400);
}

function flushNet() {
  netTimer = null;
  if (!netBuf.length) return;
  var entries = netBuf;
  netBuf = [];
  sendResult({ type: 'net', entries: entries });
}

(function hookXHR() {
  var p = XMLHttpRequest.prototype;
  var open = p.open, send = p.send, setHeader = p.setRequestHeader;

  p.open = function (method, url) {
    this.__net = { kind: 'xhr', m: String(method).toUpperCase(), u: String(url), h: {}, start: Date.now() };
    return open.apply(this, arguments);
  };

  p.setRequestHeader = function (k, v) {
    if (this.__net) this.__net.h[k] = String(v);
    return setHeader.apply(this, arguments);
  };

  p.send = function (body) {
    var n = this.__net;
    if (n && keep(n.u)) {
      n.b = clip(body, 4000);
      var self = this;
      this.addEventListener('load', function () {
        n.s = self.status;
        n.ms = Date.now() - n.start;
        try { n.rh = self.getAllResponseHeaders(); } catch (e) {}
        try { n.rb = clip(self.responseText, 8000); } catch (e) { n.rb = '<unreadable>'; }
        pushNet(n);
      });
      this.addEventListener('error', function () {
        n.s = 0;
        n.ms = Date.now() - n.start;
        n.err = 'network error';
        pushNet(n);
      });
      this.addEventListener('abort', function () {
        n.s = 0;
        n.ms = Date.now() - n.start;
        n.err = 'aborted';
        pushNet(n);
      });
    }
    return send.apply(this, arguments);
  };
})();

(function hookFetch() {
  if (!window.fetch) return;
  var orig = window.fetch;
  window.fetch = function (input, init) {
    var u = typeof input === 'string' ? input : (input && input.url) || String(input);
    var m = (init && init.method) || (input && input.method) || 'GET';
    if (!keep(u)) return orig.apply(this, arguments);

    var rec = {
      kind: 'fetch',
      m: String(m).toUpperCase(),
      u: String(u),
      h: (init && init.headers) ? clip(init.headers, 2000) : '',
      b: (init && init.body) ? clip(init.body, 4000) : '',
      start: Date.now()
    };

    var promise = orig.apply(this, arguments);
    promise.then(function (res) {
      rec.s = res.status;
      rec.ms = Date.now() - rec.start;
      try {
        rec.rb = clip(res.headers ? Array.from(res.headers.entries()) : '', 2000);
      } catch (e) {}
      try {
        res.clone().text().then(function (t) { rec.body = clip(t, 8000); pushNet(rec); },
          function () { pushNet(rec); });
      } catch (e) {
        pushNet(rec);
      }
    }, function (e) {
      rec.s = 0;
      rec.ms = Date.now() - rec.start;
      rec.err = String(e);
      pushNet(rec);
    });
    return promise;
  };
})();

function collectResources() {
  try {
    if (!performance || !performance.getEntriesByType) return;
    var entries = performance.getEntriesByType('resource') || [];
    entries.forEach(function (e) {
      if (!keep(e.name) || seenResources[e.name]) return;
      seenResources[e.name] = 1;
      pushNet({
        kind: 'resource',
        m: 'GET',
        u: e.name,
        s: 0,
        ms: Math.round(e.duration || 0),
        size: e.transferSize || e.encodedBodySize || 0,
        initiator: e.initiatorType || ''
      });
    });
  } catch (e) {}
}

if (window.addEventListener) {
  window.addEventListener('load', function () { setTimeout(collectResources, 250); });
}
setInterval(collectResources, 4000);

// ---------- command handling ----------

function handleCmd(cmd) {
  if (!cmd) return;
  if (cmd.type === 'reload') {
    location.reload();
  } else if (cmd.type === 'js') {
    suppressNextError = true;
    var captured = [];
    var origLog = console.log, origWarn = console.warn, origErr = console.error, origInfo = console.info;
    console.log = function () { captured.push({ k: 'log', a: Array.prototype.slice.call(arguments).map(String) }); origLog.apply(console, arguments); };
    console.warn = function () { captured.push({ k: 'warn', a: Array.prototype.slice.call(arguments).map(String) }); origWarn.apply(console, arguments); };
    console.error = function () { captured.push({ k: 'error', a: Array.prototype.slice.call(arguments).map(String) }); origErr.apply(console, arguments); };
    console.info = function () { captured.push({ k: 'info', a: Array.prototype.slice.call(arguments).map(String) }); origInfo.apply(console, arguments); };
    try {
      var result = (1, eval)(cmd.code);
      var str = result === undefined ? 'undefined' :
                typeof result === 'object' ? JSON.stringify(result, null, 2) : String(result);
      sendResult({ type: 'result', id: cmd.id, value: str, logs: captured });
    } catch (e) {
      sendResult({ type: 'error', id: cmd.id, value: e.stack || e.message || String(e), logs: captured });
    } finally {
      console.log = origLog;
      console.warn = origWarn;
      console.error = origErr;
      console.info = origInfo;
    }
  } else if (cmd.type === 'html') {
    document.body.innerHTML = cmd.html;
    sendResult({ type: 'result', id: cmd.id, value: '(HTML updated)' });
  } else if (cmd.type === 'inspect') {
    sendResult({ type: 'inspect', id: cmd.id, value: document.documentElement.outerHTML });
  } else if (cmd.type === 'getDom') {
    sendResult({ type: 'dom', id: cmd.id, value: document.documentElement.outerHTML });
  } else if (cmd.type === 'getUrl') {
    sendResult({ type: 'url', id: cmd.id, value: location.href });
  } else if (cmd.type === 'cloneDom') {
    var html = '<!DOCTYPE html>' + document.documentElement.outerHTML;
    sendResult({ type: 'dom', id: cmd.id, value: html });
  } else if (cmd.type === 'getNet') {
    flushNet();
    sendResult({ type: 'net', entries: netAll.slice(), full: true });
  } else if (cmd.type === 'clearNet') {
    netAll = [];
    netBuf = [];
    seenResources = {};
    sendResult({ type: 'result', id: cmd.id, value: 'network log cleared' });
  } else if (cmd.type === 'setNet') {
    netEnabled = cmd.enabled !== false;
    sendResult({ type: 'result', id: cmd.id, value: 'network capture ' + (netEnabled ? 'on' : 'off') });
  } else if (cmd.type === 'getStorage') {
    var ls = {}, ss = {};
    try { Object.keys(localStorage).forEach(function (k) { ls[k] = localStorage.getItem(k); }); } catch (e) {}
    try { Object.keys(sessionStorage).forEach(function (k) { ss[k] = sessionStorage.getItem(k); }); } catch (e) {}
    sendResult({
      type: 'storage',
      cookies: document.cookie,
      localStorage: ls,
      sessionStorage: ss,
      href: location.href,
      ua: navigator.userAgent
    });
  } else if (cmd.type === 'getGlobals') {
    var keys = ['antie', 'tap', 'iplayer', 'window.telemetryEnabled', 'window.sendTelemetry'];
    var out = {};
    keys.forEach(function (k) {
      try { out[k] = clip(window[k], 4000); } catch (e) { out[k] = 'ERR'; }
    });
    sendResult({ type: 'storage', globals: out });
  } else if (cmd.type === 'frameLoad') {
    var f = frame();
    if (!f) { sendResult({ type: 'frameResult', what: 'load', value: 'no iframe found' }); return; }
    f.src = cmd.url || FRAME_URL;
    sendResult({ type: 'frameResult', what: 'load', value: f.src });
  } else if (cmd.type === 'frameInfo') {
    var w = frameWin();
    if (!w) { sendResult({ type: 'frameResult', what: 'info', value: 'no iframe window' }); return; }
    var info = {
      href: w.location.href,
      title: w.document.title,
      readyState: w.document.readyState,
      ua: w.navigator.userAgent,
      sameOrigin: true,
      globals: {}
    };
    ['antie', 'tap', 'iplayer', 'telemetryEnabled'].forEach(function (k) {
      try { info.globals[k] = clip(w[k], 4000); } catch (e) { info.globals[k] = 'ERR'; }
    });
    sendResult({ type: 'frameResult', what: 'info', value: JSON.stringify(info, null, 2) });
  } else if (cmd.type === 'frameEval') {
    var w = frameWin();
    if (!w) { sendResult({ type: 'frameResult', what: 'eval', value: 'no iframe window' }); return; }
    try {
      var r = w.eval(cmd.code);
      var s = r === undefined ? 'undefined' :
              typeof r === 'object' ? JSON.stringify(r, null, 2) : String(r);
      sendResult({ type: 'frameResult', what: 'eval', value: s });
    } catch (e) {
      sendResult({ type: 'frameResult', what: 'eval', value: e.stack || e.message || String(e) });
    }
  } else if (cmd.type === 'frameDom') {
    var d = frameDoc();
    if (!d) { sendResult({ type: 'frameResult', what: 'dom', value: 'no iframe document' }); return; }
    sendResult({ type: 'frameResult', what: 'dom', value: '<!DOCTYPE html>' + d.documentElement.outerHTML });
  } else if (cmd.type === 'frameHook') {
    var w = frameWin();
    if (!w) { sendResult({ type: 'frameResult', what: 'hook', value: 'no iframe window' }); return; }
    try {
      var x = new XMLHttpRequest();
      x.open('GET', '/app.js', false);
      x.send();
      w.__devChild = true;
      w.__devContext = 'app';
      w.eval(x.responseText);
      sendResult({ type: 'frameResult', what: 'hook', value: 'bridge injected into iframe' });
    } catch (e) {
      sendResult({ type: 'frameResult', what: 'hook', value: e.stack || e.message || String(e) });
    }
  } else if (cmd.type === 'mirrorSnap') {
    mirrorResult(null);
  } else if (cmd.type === 'mirrorEvent') {
    var mirErr = null;
    try {
      if (cmd.kind === 'key') {
        fireKey(cmd.code, 'keydown');
        fireKey(cmd.code, 'keypress');
        fireKey(cmd.code, 'keyup');
      } else if (cmd.kind === 'scroll') {
        var se = elFromPath(cmd.path);
        if (se) {
          if (cmd.top != null) se.scrollTop = cmd.top;
          if (cmd.left != null) se.scrollLeft = cmd.left;
        }
      } else if (cmd.kind === 'hover') {
        var he = elFromPath(cmd.path);
        if (he) dispatchPointer(he);
      } else {
        var ce = elFromPath(cmd.path);
        if (ce) {
          try { ce.scrollIntoView(false); } catch (e) {}
          try { if (ce.focus) ce.focus(); } catch (e) {}
          dispatchPointer(ce);
        } else {
          mirErr = 'element not found for path ' + cmd.path;
        }
      }
    } catch (e) {
      mirErr = e.stack || e.message || String(e);
    }
    // Let the app render the result of the interaction before snapshotting.
    setTimeout(function () { mirrorResult(mirErr); }, 300);
  }
}

function sendResult(data) {
  data.ctx = data.ctx || window.__devContext || 'wrapper';
  var xhr = new XMLHttpRequest();
  xhr.open('POST', '/__result');
  xhr.setRequestHeader('Content-Type', 'application/json');
  xhr.send(JSON.stringify(data));
}

// Poll for commands from devtools
function pollCmd() {
  var xhr = new XMLHttpRequest();
  var isTop = (window === window.top && !window.__devChild);
  // Long poll: the server holds the request until a command exists, so
  // commands reach the device almost instantly and with far fewer requests.
  xhr.open('GET', isTop ? '/__cmd?top=1' : '/__cmd', true);
  xhr.timeout = 20000;
  xhr.onload = function () {
    try {
      var data = JSON.parse(xhr.responseText);
      if (data.cmd) handleCmd(data.cmd);
    } catch (e) {}
    pollCmd();
  };
  xhr.onerror = function () { setTimeout(pollCmd, 800); };
  xhr.ontimeout = function () { pollCmd(); };
  xhr.send();
}

window.onerror = function (msg, src, line, col, err) {
  if (suppressNextError) {
    suppressNextError = false;
    return;
  }
  var full = msg + '\n  ' + src + ':' + line + ':' + col + (err ? '\n  ' + (err.stack || err) : '');
  queueLog('uncaught', [full]);
  showOverlay('[ERROR] ' + full);
};

window.onunhandledrejection = function (e) {
  var r = e.reason;
  var full = r && r.stack ? r.stack : String(r);
  queueLog('reject', [full]);
  showOverlay('[UNHANDLED] ' + full);
};

document.addEventListener('error', function (e) {
  if (e.target && e.target.tagName === 'SCRIPT') {
    var src = e.target.src || 'inline';
    queueLog('error', ['[SCRIPT FAILED] ' + src]);
    showOverlay('[SCRIPT FAILED] ' + src);
  }
}, true);

// ---------- screen mirror (everything runs on the device) ----------

function targetWin() {
  if (window.__devChild) return window;
  var w = frameWin();
  return w || window;
}

function targetDoc() {
  try { return targetWin().document; } catch (e) { return null; }
}

function elChildrenOf(el) {
  var out = [], n = el.firstChild;
  while (n) { if (n.nodeType === 1) out.push(n); n = n.nextSibling; }
  return out;
}

// Path = indices of element children from <html> downwards, e.g. "0.2.11".
function nodePath(el) {
  var doc = targetDoc();
  if (!doc) return '';
  var parts = [];
  while (el && el.nodeType === 1 && el !== doc.documentElement) {
    var idx = 0, sib = el.previousSibling;
    while (sib) { if (sib.nodeType === 1) idx++; sib = sib.previousSibling; }
    parts.unshift(idx);
    el = el.parentNode;
  }
  return parts.join('.');
}

function elFromPath(path) {
  var doc = targetDoc();
  if (!doc) return null;
  var cur = doc.documentElement;
  var parts = path ? String(path).split('.') : [];
  for (var i = 0; i < parts.length; i++) {
    var kids = elChildrenOf(cur);
    cur = kids[Number(parts[i])];
    if (!cur) return null;
  }
  return cur;
}

function escapeAttr(s) {
  if (!escapeAttr.re) {
    var amp = String.fromCharCode(38);
    escapeAttr.map = {};
    escapeAttr.map[amp] = amp + 'amp;';
    escapeAttr.map['<'] = amp + 'lt;';
    escapeAttr.map['>'] = amp + 'gt;';
    escapeAttr.map['"'] = amp + 'quot;';
    escapeAttr.re = /[&<>"]/g;
  }
  return String(s).replace(escapeAttr.re, function (c) { return escapeAttr.map[c]; });
}

var VOID_TAGS = { br: 1, img: 1, input: 1, hr: 1, meta: 1, link: 1, area: 1, base: 1, col: 1, embed: 1, source: 1, track: 1, wbr: 1 };

function serializeInner(el, path) {
  var out = '';
  var kids = el.childNodes, k = 0;
  for (var j = 0; j < kids.length; j++) {
    var n = kids[j];
    if (n.nodeType === 1) { out += serializeNode(n, path ? path + '.' + k : String(k)); k++; }
    else if (n.nodeType === 3) out += escapeAttr(n.nodeValue);
    else if (n.nodeType === 8) out += '<!--' + escapeAttr(n.nodeValue) + '-->';
  }
  return out;
}

function serializeNode(el, path) {
  var tag = String(el.tagName).toLowerCase();
  if (tag === 'script' || tag === 'noscript') return '';
  var out = '<' + tag + ' data-devpath="' + path + '"';
  for (var i = 0; i < el.attributes.length; i++) {
    var a = el.attributes[i];
    if (a.name === 'data-devpath') continue;
    out += ' ' + a.name + '="' + escapeAttr(a.value) + '"';
  }
  if (VOID_TAGS[tag]) return out + ' />';
  return out + '>' + serializeInner(el, path) + '</' + tag + '>';
}

var mirrorStylesCache = { text: null, count: -1, checkedAt: 0 };

// Building the style blob means concatenating ~336 KB of <style> markup, which
// is slow on the device. Rebuild it only when the style node count changes or
// after 3 seconds, and otherwise hand back the same string by reference.
function currentStyles() {
  var doc = targetDoc();
  if (!doc) return '';
  var styleEls = doc.getElementsByTagName('style');
  var now = Date.now();
  if (mirrorStylesCache.text !== null &&
      mirrorStylesCache.count === styleEls.length &&
      now - mirrorStylesCache.checkedAt < 3000) {
    return mirrorStylesCache.text;
  }
  var styles = '';
  for (var i = 0; i < styleEls.length; i++) styles += styleEls[i].outerHTML;
  mirrorStylesCache.text = styles;
  mirrorStylesCache.count = styleEls.length;
  mirrorStylesCache.checkedAt = now;
  return styles;
}

var mirrorStylesSent = null;

function mirrorSnapshot() {
  var doc = targetDoc();
  if (!doc) return null;
  // Styles change rarely but are most of the payload: send them only when the
  // string actually differs from the one the dev panel already has.
  var styles = currentStyles();
  var stylesChanged = (mirrorStylesSent === null) ||
    (styles.length !== mirrorStylesSent.length) || (styles !== mirrorStylesSent);
  mirrorStylesSent = styles;
  var w = targetWin();
  var bodyEl = doc.body;
  var bodyAttrs = {}, htmlAttrs = {};
  if (bodyEl) {
    for (var i = 0; i < bodyEl.attributes.length; i++) {
      bodyAttrs[bodyEl.attributes[i].name] = bodyEl.attributes[i].value;
    }
  }
  // The layout/theme classes (e.g. "telly-layout-720") live on <html> and drive
  // dozens of CSS rules, so mirror them too.
  var htmlEl = doc.documentElement;
  if (htmlEl) {
    for (var j = 0; j < htmlEl.attributes.length; j++) {
      htmlAttrs[htmlEl.attributes[j].name] = htmlEl.attributes[j].value;
    }
  }
  return {
    styles: stylesChanged ? styles : '',
    stylesChanged: stylesChanged,
    htmlAttrs: htmlAttrs,
    bodyAttrs: bodyAttrs,
    body: bodyEl ? serializeInner(bodyEl, nodePath(bodyEl)) : '',
    w: w.innerWidth || 1280,
    h: w.innerHeight || 720,
    href: w.location.href
  };
}

function fireKey(code, type) {
  var doc = targetDoc();
  if (!doc) return false;
  var target = doc.body || doc;
  var ev;
  try { ev = doc.createEvent('Events'); } catch (e) { ev = doc.createEvent('Event'); }
  ev.initEvent(type || 'keydown', true, true);
  try { ev.keyCode = code; ev.which = code; ev.charCode = 0; } catch (e) {}
  target.dispatchEvent(ev);
  return true;
}

function dispatchPointer(el) {
  var doc = el.ownerDocument;
  var types = ['mousedown', 'mouseup', 'click'];
  for (var i = 0; i < types.length; i++) {
    var ev;
    try { ev = doc.createEvent('MouseEvents'); ev.initMouseEvent(types[i], true, true, doc.defaultView, 1, 0, 0, 0, 0, false, false, false, false, 0, null); }
    catch (e) { ev = doc.createEvent('Events'); ev.initEvent(types[i], true, true); }
    el.dispatchEvent(ev);
  }
}

function mirrorResult(err) {
  sendResult({ type: 'mirror', snapshot: mirrorSnapshot(), err: err || null });
}

window.__dev = {
  net: netAll,
  send: sendResult,
  flush: flushNet,
  getNet: function () { return netAll; },
  clearNet: function () { netAll = []; netBuf = []; seenResources = {}; },
  frame: frame,
  frameWin: frameWin,
  frameDoc: frameDoc
};

// Any frame may poll: the dev server only hands commands to polls marked
// ?top=1 and falls back to any client after a few seconds, so nothing can
// steal commands. Only copies injected by frameHook (__devChild) stay quiet.
if (!window.__devChild) pollCmd();
