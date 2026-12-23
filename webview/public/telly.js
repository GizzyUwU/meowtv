// telly.js — NowTV/Roku Telly webview framework.
// Built from the platform conventions we mapped: the BBC app's CEA-2014 VK
// key table (incl. Telly extensions), the native plugin surface (registry /
// device / video / syslog / aes / page-control), and the tap shim contract.
// ES5 only — the webview is Qt WebKit / JSC (no let/const/arrows/Promise).
//
//   Telly.on('ok', fn)            subscribe to remote buttons
//   Telly.button({label,onOk})    focusable TV button (D-pad nav)
//   Telly.registry.get/set        persistent on-device store (section,key)
//   Telly.device.info()           firmware/device info via x-device plugin
//   Telly.video.*                 native playback plugin
//   Telly.log('...')              on-screen debug console + dev bridge
(function () {
  'use strict';

  // ---------- the platform key table (from the BBC app's VK map) ----------
  var KEYS = {
    ENTER: 13, OK: 13, BACK_SPACE: 8, SPACE: 32,
    LEFT: 37, UP: 38, RIGHT: 39, DOWN: 40,
    VK_RED: 403, VK_GREEN: 404, VK_YELLOW: 405, VK_BLUE: 406,
    HELP: 156, SEARCH: 112, AUDIODESCRIPTION: 113, HD: 114,
    PLAY: 415, PAUSE: 19, PLAY_PAUSE: 402, STOP: 413,
    PREV: 424, NEXT: 425, FAST_FWD: 417, REWIND: 412,
    INFO: 457, SUBTITLE: 460, BACK: 461,
    VOLUME_UP: 447, VOLUME_DOWN: 448, MUTE: 449
  };
  var NAME = {};   // code -> canonical name
  (function () {
    for (var i = 0; i < 10; i++) KEYS[String(i)] = 48 + i;
    for (var c = 65; c <= 90; c++) KEYS[String.fromCharCode(c)] = c;
    for (var k in KEYS) if (NAME[KEYS[k]] === undefined) NAME[KEYS[k]] = k.toLowerCase();
  })();

  // aliases so Telly.on('ok'|'select'|'back'...) all work
  var ALIAS = { select: 'ok', enter: 'ok', backspace: 'back', rewind: 'rewind', forward: 'fast_fwd', ff: 'fast_fwd' };

  // ---------- events ----------
  var listeners = {};
  function on(name, fn) {
    name = ALIAS[name] || name;
    (listeners[name] = listeners[name] || []).push(fn);
    return fn;
  }
  function off(name, fn) {
    name = ALIAS[name] || name;
    var l = listeners[name] || [];
    for (var i = l.length - 1; i >= 0; i--) if (l[i] === fn) l.splice(i, 1);
  }
  function emit(name, ev) {
    var l = listeners[name] || [];
    for (var i = 0; i < l.length; i++) {
      try { l[i](ev); } catch (e) { log('handler error [' + name + ']: ' + e); }
    }
  }

  // ---------- layout: follow the platform contract (tap.layout) ----------
  // The Telly platform hands apps a layout class: 540 / 720 / 1080.
  // Everything in the framework scales from it, and the UI stays inside a
  // 5% overscan-safe margin the way TV apps are supposed to.
  var LAYOUT = 0, LAYOUT_SOURCE = 'tap';
  try { if (window.tap && window.tap.layout) LAYOUT = parseInt(window.tap.layout, 10); } catch (e) {}
  if (!LAYOUT) {
    var h = screen.height || 720;
    LAYOUT = h >= 1000 ? 1080 : (h >= 600 ? 720 : 540);
    LAYOUT_SOURCE = 'screen(' + h + 'p)';
  }
  var SCALE = LAYOUT / 720;
  var SAFE = Math.round(LAYOUT * 0.05);

  // ---------- on-screen console ----------
  var logEl = null;
  function log(msg) {
    var line = '[' + new Date().toTimeString().slice(0, 8) + '] ' + msg;
    try { console.log('[telly] ' + msg); } catch (e) {}
    if (!logEl) {
      logEl = document.createElement('pre');
      logEl.id = 'telly-log';
      logEl.style.cssText = 'position:fixed;left:8px;top:8px;right:8px;max-height:30%;' +
        'overflow:hidden;background:rgba(0,0,0,.75);color:#7f7;font:14px/1.4 monospace;' +
        'padding:8px;border-radius:4px;z-index:2147483646;white-space:pre-wrap;margin:0';
      (document.body || document.documentElement).appendChild(logEl);
    }
    logEl.textContent = line + '\n' + logEl.textContent.slice(0, 2500);
  }

  // ---------- focus + D-pad navigation ----------
  // Grid semantics: each UI group (a box) is a vertical list. Up/Down walk
  // inside the focused group, Left/Right move between groups.
  var groups = [];   // { key, items: [], idx }
  var curG = -1;

  function groupFor(key) {
    for (var i = 0; i < groups.length; i++) if (groups[i].key === key) return groups[i];
    var g = { key: key, items: [], idx: 0 };
    groups.push(g);
    return g;
  }

  function focusedEl() {
    return (curG >= 0 && groups[curG]) ? groups[curG].items[groups[curG].idx] : null;
  }

  function register(el, opts) {
    var g = groupFor((opts && opts.parent) || document.body);
    g.items.push(el);
    if (curG < 0) setFocus(groups.length - 1, 0);
  }

  function setFocus(gi, ii) {
    var prev = focusedEl();
    if (prev) {
      prev.className = prev.className.replace(/\s*telly-focus/g, '');
      var po = prev.__telly;
      if (po && po.onBlur) try { po.onBlur(); } catch (e) {}
    }
    curG = gi;
    var g = groups[gi];
    g.idx = ii;
    var el = g.items[ii];
    if (!el) return;
    el.className += ' telly-focus';
    var u = el.__telly;
    if (u && u.onFocus) try { u.onFocus(); } catch (e) {}
    try { el.scrollIntoView(false); } catch (e) {}
  }

  function move(dir) {
    if (!groups.length) return;
    var g = groups[curG], ng;
    if (dir === 'up') setFocus(curG, (g.idx - 1 + g.items.length) % g.items.length);
    else if (dir === 'down') setFocus(curG, (g.idx + 1) % g.items.length);
    else if (dir === 'left') {
      ng = (curG - 1 + groups.length) % groups.length;
      setFocus(ng, Math.min(groups[ng].idx, groups[ng].items.length - 1));
    } else if (dir === 'right') {
      ng = (curG + 1) % groups.length;
      setFocus(ng, Math.min(groups[ng].idx, groups[ng].items.length - 1));
    }
  }

  function activate() {
    var el = focusedEl();
    if (el && el.__telly && el.__telly.onOk) {
      try { el.__telly.onOk(el); } catch (e) { log('onOk error: ' + e); }
    }
  }

  function focusEl(el) {
    for (var i = 0; i < groups.length; i++) {
      var g = groups[i];
      for (var j = 0; j < g.items.length; j++) {
        if (g.items[j] === el) { setFocus(i, j); return true; }
      }
    }
    return false;
  }

  function clearGroup(key) {
    var g = groupFor(key);
    g.items = [];
    g.idx = 0;
    return g;
  }

  // ---------- remote input ----------
  var lastKey = '', lastKeyAt = 0;
  function onKey(ev) {
    var code = ev.keyCode || ev.which;
    var name = NAME[code];
    if (!name) {
      log('unmapped keyCode ' + code + (ev.code ? ' (code=' + ev.code + ')' : '') + ' — add to KEYS');
      name = 'key' + code;
    }
    name = ALIAS[name] || name;   // 'enter' -> 'ok', etc.

    // the platform delivers physical presses as duplicate keydowns
    var now = Date.now();
    if (name === lastKey && now - lastKeyAt < 250) return;
    lastKey = name; lastKeyAt = now;

    log('key ' + name + ' (' + code + ')');
    if (name === 'up' || name === 'down' || name === 'left' || name === 'right') {
      move(name);
      ev.preventDefault();
    } else if (name === 'ok') {
      activate();
      ev.preventDefault();
    }
    emit(name, ev);
  }
  document.addEventListener('keydown', onKey, false);

  // ---------- UI ----------
  function button(opts) {
    var el = document.createElement('div');
    el.className = 'telly-btn';
    el.textContent = opts.label;
    el.__telly = opts;
    (opts.parent || document.body).appendChild(el);
    register(el, opts);
    return el;
  }

  function injectCss() {
    var s = document.createElement('style');
    s.textContent =
      '#telly-ui{padding:' + SAFE + 'px}' +
      '#telly-ui{display:flex;flex-direction:column;align-items:flex-start}' +
      '.telly-btn{display:block;margin:' + Math.round(8 * SCALE) + 'px;padding:' +
      Math.round(14 * SCALE) + 'px ' + Math.round(22 * SCALE) + 'px;background:#1c1c1c;' +
      'color:#ddd;font:' + Math.round(20 * SCALE) + 'px/1.2 sans-serif;border:' +
      Math.max(2, Math.round(2 * SCALE)) + 'px solid #444;border-radius:6px;' +
      'cursor:pointer;user-select:none}' +
      '.telly-btn.telly-focus{background:#2d5bd1;border-color:#7fb0ff;color:#fff;' +
      'box-shadow:0 0 14px rgba(80,140,255,.7)}';
    document.head.appendChild(s);
  }

  // ---------- plugin bindings (via the tap shim, else the raw plugins) ----------
  function plugin(id) { return document.getElementById(id); }

  var registry = {
    get: function (s, k) { try { return plugin('p-registry').get(String(s), String(k)); } catch (e) { return 'ERR ' + e; } },
    set: function (s, k, v) { try { return plugin('p-registry').set(String(s), String(k), String(v)); } catch (e) { return 'ERR ' + e; } },
    contains: function (s, k) { try { return plugin('p-registry').contains(String(s), String(k)); } catch (e) { return 'ERR ' + e; } },
    remove: function (s, k) { try { return plugin('p-registry').remove(String(s), String(k)); } catch (e) { return 'ERR ' + e; } }
  };

  var device = {
    info: function () {
      var d = plugin('p-device'), o = {};
      if (!d) return { error: 'no x-device plugin' };
      try { o.softwareVersion = d.softwareVersion(); } catch (e) {}
      try { o.name = d.name; } catch (e) {}
      try { o.locale = d.locale; } catch (e) {}
      return o;
    }
  };

  var video = {
    play: function () { return plugin('p-video').play(); },
    stop: function () { return plugin('p-video').stop(); },
    pause: function () { return plugin('p-video').pause(); },
    seek: function (s) { return plugin('p-video').seek(s | 0); },
    setSource: function (u) { plugin('p-video').src = String(u); },
    getSource: function () { return plugin('p-video').src; },
    getPlayTime: function () { return plugin('p-video').playTime; }
  };

  var syslog = {
    log: function (m) { var s = plugin('p-syslog'); return (s && s.log) ? s.log(String(m)) : 'no syslog api'; }
  };

  // ---------- demo menu ----------
  function demo(mount) {
    var host = mount || document.getElementById('telly-ui') || document.body;
    button({
      label: 'Device info', parent: host,
      onOk: function () { log('device: ' + JSON.stringify(device.info())); }
    });
    button({
      label: 'Registry counter', parent: host,
      onOk: function () {
        var n = parseInt(registry.get('mod', 'demoCount') || '0', 10) + 1;
        registry.set('mod', 'demoCount', String(n));
        log('registry mod/demoCount = ' + n + ' (persists across reboots)');
      }
    });
    button({
      label: 'Dump tap shim', parent: host,
      onOk: function () { log('tap: ' + JSON.stringify(window.__tapDump ? window.__tapDump() : 'tap.js not loaded').slice(0, 400)); }
    });
    button({
      label: 'Video status', parent: host,
      onOk: function () { log('video: src=' + video.getSource() + ' playTime=' + video.getPlayTime()); }
    });
    log('demo ready — use the remote D-pad / OK');
  }

  // ---------- boot ----------
  function boot() { injectCss(); }

  window.Telly = {
    keys: KEYS, on: on, off: off, log: log,
    layout: LAYOUT, scale: SCALE, safeMargin: SAFE, layoutSource: LAYOUT_SOURCE,
    button: button, focus: setFocus, focusEl: focusEl, register: register,
    clearGroup: clearGroup,
    registry: registry, device: device, video: video, syslog: syslog,
    demo: demo, boot: boot,
    state: function () {
      var el = focusedEl();
      var g = groups[curG] || { idx: 0, items: [] };
      return {
        focused: el ? el.textContent : null,
        group: curG, groups: groups.length,
        index: g.idx, count: g.items.length
      };
    }
  };

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot, false);
  } else { boot(); }
  log('layout ' + LAYOUT + ' (from ' + LAYOUT_SOURCE + '), scale ' + SCALE +
      ', safe margin ' + SAFE + 'px');
})();
