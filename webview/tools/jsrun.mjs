// Send JS to the webview through the dev bridge and print the result.
//   node tools/jsrun.mjs '<js code>' [waitMs] [marker]
// Needs Node 14+ (uses node:http). The bridge is server.py.
import http from 'node:http';

const code = process.argv[2];
const waitMs = Number(process.argv[3] || 5000);
const marker = process.argv[4] || null;
const base = process.env.POC_URL || 'http://127.0.0.1:3002';
const u = new URL(base);

function req(method, path, body) {
  return new Promise((resolve, reject) => {
    const r = http.request({
      host: u.hostname,
      port: u.port || 80,
      method,
      path,
      headers: body
        ? { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) }
        : {},
    }, (res) => {
      let data = '';
      res.setEncoding('utf8');
      res.on('data', (c) => { data += c; });
      res.on('end', () => {
        try { resolve(JSON.parse(data)); } catch (e) { resolve({ raw: data }); }
      });
    });
    r.on('error', reject);
    if (body) r.write(body);
    r.end();
  });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

(async () => {
  let since = 0;
  try {
    since = (await req('GET', '/__state')).events || 0;
  } catch (e) {
    process.exit(1);
  }
  await req('POST', '/__cmd', JSON.stringify({ type: 'js', code }));

  const end = Date.now() + waitMs;
  while (Date.now() < end) {
    let r;
    try {
      r = await req('GET', `/__wait?since=${since}`);
    } catch (e) {
      process.exit(1);
    }
    for (const ev of r.events || []) {
      since++;
      if (ev.type !== 'result') continue;
      const raw = JSON.stringify(ev);
      if (marker && raw.indexOf(marker) < 0) continue;
      console.log(raw);
      process.exit(0);
    }
    if ((r.total || 0) <= since) await sleep(100);
  }
  process.exit(0);
})();
