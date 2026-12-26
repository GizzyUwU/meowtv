'use strict';

const $ = (id) => document.getElementById(id);
const TOKEN_KEY = 'gizzy.store.token';

let token = new URLSearchParams(location.search).get('t') || localStorage.getItem(TOKEN_KEY) || '';
let apps = [];
let busy = false;
let pollTimer = null;

// ------------------------------------------------------------------ utils --
function toast(msg, kind) {
  const t = $('toast');
  t.textContent = msg;
  t.className = 'toast ' + (kind || '');
  clearTimeout(toast._t);
  toast._t = setTimeout(() => t.classList.add('hidden'), 6000);
}

function fmtSize(n) {
  n = Number(n) || 0;
  if (n > 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' MB';
  if (n > 1024) return (n / 1024).toFixed(0) + ' KB';
  return n + ' B';
}

function apiUrl(action, params) {
  const q = new URLSearchParams(Object.assign({ t: token }, params || {}));
  return `cgi-bin/api/${action}?${q}`;
}

async function api(action, params, opts) {
  const r = await fetch(apiUrl(action, params), opts);
  let j;
  try { j = await r.json(); } catch (e) { throw new Error('bad response from store'); }
  if (!j.ok) {
    if (j.error === 'unauthorized') { lock(); throw new Error('token rejected'); }
    throw new Error(j.error || 'request failed');
  }
  return j;
}

// ------------------------------------------------------------------- auth --
function unlock() {
  $('auth').classList.add('hidden');
  $('lib').classList.remove('hidden');
  $('up').classList.remove('hidden');
  $('selfup').classList.remove('hidden');
  $('backup').classList.remove('hidden');
  refresh();
  pollStatus();
}

function lock() {
  token = '';
  localStorage.removeItem(TOKEN_KEY);
  $('lib').classList.add('hidden');
  $('up').classList.add('hidden');
  $('selfup').classList.add('hidden');
  $('backup').classList.add('hidden');
  $('auth').classList.remove('hidden');
  $('token').focus();
}

$('authform').addEventListener('submit', (e) => {
  e.preventDefault();
  token = $('token').value.trim();
  if (!token) return;
  localStorage.setItem(TOKEN_KEY, token);
  api('status').then(unlock).catch((err) => toast(err.message, 'bad'));
});

if (token) unlock(); else lock();

// ---------------------------------------------------------------- library --
async function refresh() {
  try {
    const j = await api('apps');
    apps = j.apps || [];
    if (typeof j.free === 'number' && typeof j.min_free === 'number' && j.free < j.min_free) {
      toast(`Low storage: only ${fmtSize(j.free)} free. New packages are blocked below ${fmtSize(j.min_free)}.`, 'bad');
    }
  } catch (e) {
    toast(e.message, 'bad');
    return;
  }
  const ul = $('apps');
  ul.textContent = '';
  $('empty').classList.toggle('hidden', apps.length > 0);
  for (const a of apps) {
    const li = document.createElement('li');
    if (a.active) li.className = 'active';

    if (a.icon) {
      const img = document.createElement('img');
      img.className = 'appicon';
      img.alt = '';
      img.src = apiUrl('icon', { name: a.name });
      li.append(img);
    }

    const meta = document.createElement('div');
    meta.className = 'appmeta';
    const title = document.createElement('div');
    title.className = 'apptitle';
    title.textContent = a.title || a.name;
    if (a.active) {
      const badge = document.createElement('span');
      badge.className = 'badge';
      badge.textContent = 'store';
      title.append(badge);
    } else if (a.lib) {
      const badge = document.createElement('span');
      badge.className = 'badge lib';
      badge.textContent = 'installed';
      title.append(badge);
    }
    const sub = document.createElement('div');
    sub.className = 'appsub';
    sub.textContent = `${a.name} \u00b7 ${fmtSize(a.size)}`;
    meta.append(title, sub);

    const actions = document.createElement('div');
    actions.className = 'actions';
    actions.append(
      mkBtn(a.active ? 'Relaunch' : 'Open', () => install(a)),
      mkBtn('Launch', () => launch(a), 'ghost'),
    );
    if (!a.active) actions.append(mkBtn('Delete', () => remove(a), 'danger'));

    li.append(meta, actions);
    ul.append(li);
  }
}

function mkBtn(label, fn, cls) {
  const b = document.createElement('button');
  b.textContent = label;
  if (cls) b.className = cls;
  b.onclick = () => { if (!busy) fn(); };
  return b;
}

$('refresh').onclick = refresh;

// ---------------------------------------------------------------- actions --
async function install(a) {
  busy = true;
  if (a.active) {
    // The store channel itself lives in the dev slot: reinstall/relaunch it.
    toast(`Relaunching ${a.title || a.name}\u2026`);
    try {
      const j = await api('install', { name: a.name }, { method: 'POST' });
      const extra = j.dev_status || j.output || '';
      toast(`Relaunched ${a.title || a.name}${extra ? `\n${extra}` : ''}`, 'good');
      setTimeout(pollStatus, 1500);
    } catch (e) {
      toast(e.message, 'bad');
    } finally {
      busy = false;
      refresh();
    }
    return;
  }
  // Library apps open in the devlib slot through switch_app so each app gets
  // its own saved registry data and the store stays installed in dev.
  toast(`Opening ${a.title || a.name}\u2026`);
  try {
    await api('switch_app', { name: a.name });
    toast(`Opening ${a.title || a.name} on the TV\u2026`, 'good');
    setTimeout(pollStatus, 2500);
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
    refresh();
  }
}

async function launch(a) {
  busy = true;
  try {
    if (a && a.lib) await api('launch_lib', {}, { method: 'POST' });
    else await api('launch', {}, { method: 'POST' });
    toast(`Launched ${a.title || a.name}`, 'good');
    setTimeout(pollStatus, 1200);
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
  }
}

async function remove(a) {
  const extra = a.lib ? ' It is installed in the devlib slot and will be uninstalled from the TV.' : '';
  if (!confirm(`Delete ${a.title || a.name} from the store?${extra}`)) return;
  busy = true;
  try {
    const j = await api('delete', { name: a.name }, { method: 'POST' });
    toast(j.uninstalled ? 'Deleted and uninstalled' : 'Deleted', 'good');
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
    refresh();
  }
}

// ----------------------------------------------------------------- upload --
$('send').onclick = () => {
  const f = $('file').files[0];
  if (!f) { toast('Pick a package first', 'bad'); return; }
  const name = f.name.replace(/[^A-Za-z0-9._-]/g, '_');
  if (!/\.(zip|pkg)$/i.test(name)) { toast('Package must end in .zip or .pkg', 'bad'); return; }

  const xhr = new XMLHttpRequest();
  xhr.open('POST', apiUrl('upload', { name }));
  xhr.setRequestHeader('Content-Type', 'application/octet-stream');
  $('progress').classList.remove('hidden');
  $('bar').style.width = '0%';
  $('send').disabled = true;

  xhr.upload.onprogress = (e) => {
    if (e.lengthComputable) $('bar').style.width = (e.loaded / e.total * 100).toFixed(0) + '%';
  };
  xhr.onload = () => {
    $('send').disabled = false;
    let j = {};
    try { j = JSON.parse(xhr.responseText); } catch (e) {}
    if (j.ok) {
      toast(`Uploaded ${name}`, 'good');
      $('file').value = '';
      refresh();
    } else {
      toast(j.error || `Upload failed (${xhr.status})`, 'bad');
    }
    setTimeout(() => $('progress').classList.add('hidden'), 800);
  };
  xhr.onerror = () => {
    $('send').disabled = false;
    $('progress').classList.add('hidden');
    toast('Upload failed', 'bad');
  };
  xhr.send(f);
};

// ---------------------------------------------------------- install by URL --
function b64url(s) {
  const bytes = new TextEncoder().encode(s);
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

$('fetch').onclick = async () => {
  const url = $('url').value.trim();
  if (!/^https?:\/\//i.test(url)) { toast('Enter an http:// or https:// URL', 'bad'); return; }
  if (/^https:\/\//i.test(url)) {
    toast('The device can only download http:// URLs. For https:// use ./appstore/push.sh <url> on the PC.', 'bad');
    return;
  }
  let name = '';
  try { name = decodeURIComponent(new URL(url).pathname.split('/').pop() || ''); } catch (e) {}
  name = name.replace(/[^A-Za-z0-9._-]/g, '_');
  if (!/\.(zip|pkg)$/i.test(name)) name = (name || 'package') + '.zip';
  busy = true;
  $('fetch').disabled = true;
  toast(`Fetching ${name} on the device\u2026`);
  try {
    const j = await api('fetch', { name, b64: b64url(url) });
    toast(`Added ${j.name || name} (${fmtSize(j.size)}) to the library`, 'good');
    $('url').value = '';
    refresh();
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
    $('fetch').disabled = false;
  }
};

// ---------------------------------------------------------------- backup --
// Minimal store-method ZIP writer: packages are already compressed zips, so
// no deflate is needed (works offline, no libraries).
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(u8) {
  let c = 0xFFFFFFFF;
  for (let i = 0; i < u8.length; i++) c = CRC_TABLE[(c ^ u8[i]) & 0xFF] ^ (c >>> 8);
  return (c ^ 0xFFFFFFFF) >>> 0;
}

function makeZip(files) { // files: [{ name, data: Uint8Array }]
  const enc = new TextEncoder();
  const parts = [];
  const central = [];
  const dosTime = 0;
  const dosDate = ((2020 - 1980) << 9) | (1 << 5) | 1;
  let offset = 0;
  for (const f of files) {
    const name = enc.encode(f.name);
    const data = f.data;
    const crc = crc32(data);
    const lh = new DataView(new ArrayBuffer(30));
    lh.setUint32(0, 0x04034b50, true);
    lh.setUint16(4, 20, true);
    lh.setUint16(6, 0x0800, true);
    lh.setUint16(8, 0, true);
    lh.setUint16(10, dosTime, true);
    lh.setUint16(12, dosDate, true);
    lh.setUint32(14, crc, true);
    lh.setUint32(18, data.length, true);
    lh.setUint32(22, data.length, true);
    lh.setUint16(26, name.length, true);
    lh.setUint16(28, 0, true);
    parts.push(new Uint8Array(lh.buffer), name, data);
    const ch = new DataView(new ArrayBuffer(46));
    ch.setUint32(0, 0x02014b50, true);
    ch.setUint16(4, 20, true);
    ch.setUint16(6, 20, true);
    ch.setUint16(8, 0x0800, true);
    ch.setUint16(10, 0, true);
    ch.setUint16(12, dosTime, true);
    ch.setUint16(14, dosDate, true);
    ch.setUint32(16, crc, true);
    ch.setUint32(20, data.length, true);
    ch.setUint32(24, data.length, true);
    ch.setUint16(28, name.length, true);
    ch.setUint16(30, 0, true);
    ch.setUint16(32, 0, true);
    ch.setUint16(34, 0, true);
    ch.setUint16(36, 0, true);
    ch.setUint32(38, 0, true);
    ch.setUint32(42, offset, true);
    central.push(new Uint8Array(ch.buffer), name);
    offset += 30 + name.length + data.length;
  }
  const cdSize = central.reduce((n, p) => n + p.length, 0);
  const eocd = new DataView(new ArrayBuffer(22));
  eocd.setUint32(0, 0x06054b50, true);
  eocd.setUint16(8, files.length, true);
  eocd.setUint16(10, files.length, true);
  eocd.setUint32(12, cdSize, true);
  eocd.setUint32(16, offset, true);
  return new Blob([...parts, ...central, new Uint8Array(eocd.buffer)], { type: 'application/zip' });
}

$('backupGet').onclick = async () => {
  busy = true;
  $('backupGet').disabled = true;
  toast('Preparing backup\u2026');
  try {
    const list = await api('backup_list');
    const files = [];
    for (const f of list.files || []) {
      // The device API does not URL-decode query values: pass the backup path
      // raw (backup_list paths are restricted to [A-Za-z0-9._-/]).
      const r = await fetch(`cgi-bin/api/file?t=${encodeURIComponent(token)}&path=${f.path}`);
      if (!r.headers.get('Content-Disposition')) {
        let j = {};
        try { j = await r.json(); } catch (e) {}
        throw new Error(j.error || `could not fetch ${f.path}`);
      }
      files.push({ name: f.path, data: new Uint8Array(await r.arrayBuffer()) });
    }
    const stamp = new Date().toISOString().replace(/[-:]/g, '').replace('T', '-').slice(0, 13);
    const blob = makeZip(files);
    const a = document.createElement('a');
    const href = URL.createObjectURL(blob);
    a.href = href;
    a.download = `gizzy-store-backup-${stamp}.zip`;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(href), 10000);
    toast(`Exported ${files.length} file(s) (${fmtSize(blob.size)})`, 'good');
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
    $('backupGet').disabled = false;
  }
};

$('backupSend').onclick = () => {
  const f = $('backupFile').files[0];
  if (!f) { toast('Pick a backup zip first', 'bad'); return; }
  if (!confirm('Restore this backup? Matching packages and saved data in the library are replaced.')) return;
  const xhr = new XMLHttpRequest();
  xhr.open('POST', apiUrl('restore'));
  xhr.setRequestHeader('Content-Type', 'application/octet-stream');
  $('backupSend').disabled = true;
  xhr.onload = () => {
    $('backupSend').disabled = false;
    let j = {};
    try { j = JSON.parse(xhr.responseText); } catch (e) {}
    if (j.ok) {
      toast(`Restored ${j.packages} package(s) and ${j.snapshots} data snapshot(s)`, 'good');
      $('backupFile').value = '';
      refresh();
    } else {
      toast(j.error || `Restore failed (${xhr.status})`, 'bad');
    }
  };
  xhr.onerror = () => {
    $('backupSend').disabled = false;
    toast('Restore failed', 'bad');
  };
  xhr.send(f);
};

// -------------------------------------------------------------- self-update --
$('selfSend').onclick = () => {
  const f = $('selfFile').files[0];
  if (!f) { toast('Pick a store bundle (store.zip) or store channel (gizzy-store.zip) first', 'bad'); return; }

  const xhr = new XMLHttpRequest();
  xhr.open('POST', apiUrl('selfupdate'));
  xhr.setRequestHeader('Content-Type', 'application/octet-stream');
  $('selfProgress').classList.remove('hidden');
  $('selfBar').style.width = '0%';
  $('selfSend').disabled = true;

  xhr.upload.onprogress = (e) => {
    if (e.lengthComputable) $('selfBar').style.width = (e.loaded / e.total * 100).toFixed(0) + '%';
  };
  xhr.onload = () => {
    $('selfSend').disabled = false;
    let j = {};
    try { j = JSON.parse(xhr.responseText); } catch (e) {}
    if (j.ok) {
      $('selfFile').value = '';
      if (j.kind === 'store') {
        toast(`Store updated to ${j.store_version || 'new version'} — restarting web UI…`, 'good');
        setTimeout(() => location.reload(), 2800);
      } else {
        const extra = j.dev_status || j.output || '';
        toast(`Store channel updated${extra ? `\n${extra}` : ''}`, 'good');
        refresh();
      }
    } else {
      toast(j.error || `Update failed (${xhr.status})`, 'bad');
    }
    setTimeout(() => $('selfProgress').classList.add('hidden'), 800);
  };
  xhr.onerror = () => {
    $('selfSend').disabled = false;
    $('selfProgress').classList.add('hidden');
    toast('Update failed', 'bad');
  };
  xhr.send(f);
};

// ----------------------------------------------------------------- status --
async function pollStatus() {
  clearTimeout(pollTimer);
  if (!token) return;
  try {
    const j = await api('status');
    const label = j.active_title || j.active_package || j.active;
    const bits = [j.active ? `active: ${label}` : 'no active app'];
    if (typeof j.free === 'number') bits.push(`${fmtSize(j.free)} free`);
    if (j.store_version) bits.push(`store ${j.store_version}`);
    $('status').textContent = bits.join(' \u00b7 ');
  } catch (e) {
    $('status').textContent = 'offline';
  }
  pollTimer = setTimeout(pollStatus, 5000);
}
