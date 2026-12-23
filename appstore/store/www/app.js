'use strict';

const $ = (id) => document.getElementById(id);
const TOKEN_KEY = 'gizzy.store.token';

let token = new URLSearchParams(location.search).get('t') || localStorage.getItem(TOKEN_KEY) || '';
let apps = [];
let busy = false;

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
  refresh();
  pollStatus();
}

function lock() {
  token = '';
  localStorage.removeItem(TOKEN_KEY);
  $('lib').classList.add('hidden');
  $('up').classList.add('hidden');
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
      mkBtn('Delete', () => remove(a), 'danger'),
    );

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
  toast(`Switching to ${a.title || a.name}\u2026`);
  try {
    const j = await api('install', { name: a.name }, { method: 'POST' });
    const extra = j.dev_status || j.output || '';
    toast(`${a.active ? 'Relaunched' : 'Opened'} ${a.title || a.name}${extra ? `\n${extra}` : ''}`, 'good');
    setTimeout(pollStatus, 1500);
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
    await api('launch', {}, { method: 'POST' });
    toast(`Launched ${a.title || a.name}`, 'good');
    setTimeout(pollStatus, 1200);
  } catch (e) {
    toast(e.message, 'bad');
  } finally {
    busy = false;
  }
}

async function remove(a) {
  if (!confirm(`Delete ${a.name} from the library?`)) return;
  busy = true;
  try {
    await api('delete', { name: a.name }, { method: 'POST' });
    toast('Deleted', 'good');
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

// ----------------------------------------------------------------- status --
let pollTimer = null;
async function pollStatus() {
  clearTimeout(pollTimer);
  if (!token) return;
  try {
    const j = await api('status');
    const label = j.active_title || j.active_package || j.active;
    const bits = [j.active ? `active: ${label}` : 'no active app'];
    if (typeof j.free === 'number') bits.push(`${fmtSize(j.free)} free`);
    $('status').textContent = bits.join(' \u00b7 ');
  } catch (e) {
    $('status').textContent = 'offline';
  }
  pollTimer = setTimeout(pollStatus, 5000);
}
