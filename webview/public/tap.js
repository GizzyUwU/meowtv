// TAP platform-bridge shim — mirrors the object the BBC app builds for itself
// (index-legacy.js factory table), field for field, with the same enum
// validation style (their Qt(value, [allowed...]) pattern). Values that the
// real Telly platform would inject are backed by the native plugins instead.
//
// ES5 only: the webview is Qt WebKit (no let/const/arrows/JSON.parse is ok).
(function () {
  'use strict';

  // BBC-style enum validator: pick value if allowed, else the first allowed.
  function Q(value, allowed, field) {
    for (var i = 0; i < allowed.length; i++) {
      if (allowed[i] === value) return value;
    }
    console.log('[tap] ' + field + ': "' + value + '" not allowed, using ' + allowed[0]);
    return allowed[0];
  }

  function el(id) { return document.getElementById(id); }

  // ---------- native-backed surface (the plugin map we established) ----------
  var native = {
    deviceInfo: function () {
      var d = el('p-device'), out = {};
      if (!d) return { error: 'x-device plugin not declared' };
      try { out.softwareVersion = d.softwareVersion(); } catch (e) { out.softwareVersion = 'ERR ' + e; }
      try { out.name = d.name; } catch (e) {}
      try { out.locale = d.locale; } catch (e) {}
      return out;
    },
    registry: {
      get: function (section, key) { return el('p-registry').get(String(section), String(key)); },
      set: function (section, key, value) { return el('p-registry').set(String(section), String(key), String(value)); },
      contains: function (section, key) { return el('p-registry').contains(String(section), String(key)); },
      remove: function (section, key) {
        try { return el('p-registry').remove(String(section), String(key)); } catch (e) { return 'ERR ' + e; }
      }
    },
    mediaPlayer: {
      play: function () { return el('p-video').play(); },
      stop: function () { return el('p-video').stop(); },
      pause: function () { return el('p-video').pause(); },
      seek: function (seconds) { return el('p-video').seek(seconds | 0); },
      setSource: function (url) { el('p-video').src = String(url); },
      getSource: function () { return el('p-video').src; },
      getPlayTime: function () { return el('p-video').playTime; }
    },
    syslog: {
      log: function (msg) {
        var s = el('p-syslog');
        return (s && s.log) ? s.log(String(msg)) : 'no syslog API on this firmware';
      }
    },
    aes: {
      update: function (data) { return el('p-aes').update(data); },
      decrypt: function (keys, ivs, blocks) { return el('p-aes').decrypt(keys || [], ivs || [], blocks || []); }
    },
    pageControl: {
      exit: function () { return el('p-page').exit(); }
    }
  };

  // ---------- launch params (the platform would supply these) ----------
  var params = {};
  try {
    var qs = location.search.replace(/^\?/, '').split('&');
    for (var i = 0; i < qs.length; i++) {
      var kv = qs[i].split('=');
      if (kv[0]) params[decodeURIComponent(kv[0])] = decodeURIComponent(kv[1] || '');
    }
  } catch (e) {}

  // ---------- the tap object, field for field like the BBC shim ----------
  var tap = {
    // the three the app reads at boot
    runningEnvironment: Q(params.env || 'test', ['live', 'test'], 'runningEnvironment'),
    launchInformation: {
      forceTelemetry: String(params.forceTelemetry || 'false'),
      appId: params.appId || '11703',            // BBC iPlayer channel id here
      channelVersion: params.channelVersion || '3.4.105000078',
      source: params.source || 'launcher'
    },
    flagpoles: {},                                // filled below from flagpoles.json

    // the validated config bag from the factory table
    config: {},
    forceCdn: (params.forceCdn === 'true'),
    imageChefEnv: Q(params.imageChefEnv || 'live', ['int', 'test', 'stage', 'live'], 'imageChefEnv'),
    layout: Q(screen.height >= 1080 ? 1080 : (screen.height >= 720 ? 720 : 540), [540, 720, 1080], 'layout'),
    loglevel: Q(params.loglevel || 'info', ['none', 'error', 'warn', 'info', 'debug', 'all'], 'loglevel'),
    logstrategy: Q(params.logstrategy || 'default', ['onscreen', 'default'], 'logstrategy'),
    martechEnv: Q(params.martechEnv || 'test', ['int', 'stage', 'test'], 'martechEnv'),
    mediaselector: Q(params.mediaselector || 'prod', ['prod', 'dev'], 'mediaselector'),
    mvtDataMode: Q(params.mvtDataMode || 'default', ['precert', 'qa', 'beta', 'default', 'qa:qa'], 'mvtDataMode'),
    splash: Q(params.splash || 'static', ['none', 'static', 'anim'], 'splash'),
    testMediaPlayer: Q(params.testMediaPlayer || 'none', ['none', 'doctorWhoDay'], 'testMediaPlayer'),
    tMediaPlayer: Q(params.tMediaPlayer === 'false' ? false : true, [false, true, 'noAutoInit'], 'tMediaPlayer'),

    // time: the app falls back to the system clock when the platform omits it
    serverTimeObject: {
      timeInSeconds: 0,
      refresh: function () { this.timeInSeconds = Date.now() / 1000; return this; }
    },

    // the handle the app copies: window.iplayer = window.tap.iplayer
    iplayer: {
      deviceInfo: native.deviceInfo,
      registry: native.registry,
      mediaPlayer: native.mediaPlayer,
      syslog: native.syslog,
      aes: native.aes
    },

    // the whole plugin surface, named like a platform capability table
    native: native
  };
  tap.serverTimeObject.refresh();

  window.tap = tap;
  try { window.iplayer = tap.iplayer; } catch (e) {}

  // flagpoles: fetch the real flags the way the app does
  // (https://www.<env>.bbctvapps.co.uk/flagpoles.json -> our origin passthrough)
  try {
    var x = new XMLHttpRequest();
    x.open('GET', '/flagpoles.json', true);
    x.onreadystatechange = function () {
      if (x.readyState === 4) {
        if (x.status === 200) {
          try { tap.flagpoles = JSON.parse(x.responseText); } catch (e) { tap.flagpoles = { parseError: String(e) }; }
          console.log('[tap] flagpoles loaded: ' + Object.keys(tap.flagpoles).length + ' entries');
        } else {
          tap.flagpoles = { fetchError: x.status };
        }
      }
    };
    x.send();
  } catch (e) {}

  // dump: every feature this shim provides (functions summarised)
  window.__tapDump = function () {
    function shape(v, depth) {
      if (typeof v === 'function') return 'fn(' + v.length + ')';
      if (v === null || v === undefined || typeof v !== 'object') return v;
      if (depth <= 0) return '{...}';
      var out = {};
      for (var k in v) {
        try { out[k] = shape(v[k], depth - 1); } catch (e) { out[k] = 'ERR'; }
      }
      return out;
    }
    return shape(tap, 3);
  };

  console.log('[tap] bridge installed: ' + Object.keys(tap).join(', '));
})();
