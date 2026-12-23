// config.js - defaults and helpers for the WebView PoC console.
// Runtime values come from /__config (served by server.py from config.jsonc)
// and toggles are cached in localStorage on the device.
// ES5 only: the webview is Qt WebKit / JSC.
(function () {
  'use strict';

  var DEFAULTS = {
    version: 1,
    autoRun: false,
    verboseLogs: false,
    timestamps: true,
    logLimit: 500,
    pcIp: '',
    listeners: {
      drop: { port: 4466 },
      root: { port: 5566 },
      externalTerm: { enabled: false, port: 2324 }
    },
    exploit: {
      harness: '/exploit/harness.js',
      root: '/exploit/root.js'
    }
  };

  var KEY = 'poc.config';

  function clone(o) {
    var r = {}, k;
    for (k in o) if (o.hasOwnProperty(k)) {
      r[k] = (o[k] && typeof o[k] === 'object' && !Array.isArray(o[k])) ? clone(o[k]) : o[k];
    }
    return r;
  }

  function merge(base, over) {
    var out = clone(base), k;
    if (!over) return out;
    for (k in over) if (over.hasOwnProperty(k)) {
      if (over[k] && typeof over[k] === 'object' && !Array.isArray(over[k]) &&
          out[k] && typeof out[k] === 'object') {
        out[k] = merge(out[k], over[k]);
      } else {
        out[k] = over[k];
      }
    }
    return out;
  }

  function loadLocal() {
    try {
      var raw = window.localStorage && localStorage.getItem(KEY);
      return raw ? JSON.parse(raw) : null;
    } catch (e) { return null; }
  }

  function saveLocal(cfg) {
    try { localStorage.setItem(KEY, JSON.stringify(cfg)); } catch (e) {}
  }

  window.PocConfig = {
    defaults: DEFAULTS,
    merge: merge,
    clone: clone,
    loadLocal: loadLocal,
    saveLocal: saveLocal
  };
})();
