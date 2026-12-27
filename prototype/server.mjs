// Usage Bar: a local server that turns `codexbar usage --format json` into the panel.
// CodexBar stays the data engine (auth, 100+ providers); this only draws it.
//   node server.mjs           -> http://localhost:4319
//   PORT=5000 node server.mjs
import http from 'node:http';
import { execFile } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';

const PORT = Number(process.env.PORT) || 4319;
const BIN = process.env.CODEXBAR_BIN || 'codexbar';
const FRESH_MS = 60_000;
const ROOT = join(fileURLToPath(new URL('.', import.meta.url)), 'public');
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.ttf': 'font/ttf', '.png': 'image/png' };

/** Runs the CLI. It exits 1 when any provider fails but still prints the JSON, so stdout is what counts. */
function codexbar(args, timeout = 90_000) {
  return new Promise((resolve, reject) => {
    execFile(BIN, ['usage', '--format', 'json', ...args], { timeout, maxBuffer: 16 << 20 }, (error, stdout, stderr) => {
      try { resolve(JSON.parse(stdout)); }
      catch { reject(new Error((stderr || error?.message || 'codexbar returned no JSON').trim().split('\n').pop())); }
    });
  });
}

/**
 * Fetching everything at once makes slow probes (Claude's takes ~14s) time out, so each provider
 * that failed with a timeout gets one more try on its own.
 */
async function fetchAll() {
  const all = await codexbar([]);
  const retried = await Promise.all(all.map(async entry => {
    if (!/timed out|timeout/i.test(entry.error?.message ?? '')) return entry;
    try { return (await codexbar(['--provider', entry.provider]))[0] ?? entry; }
    catch { return entry; }
  }));
  return { fetchedAt: new Date().toISOString(), providers: retried };
}

let cache = null;
let inflight = null;
async function usage(force) {
  if (!force && cache && Date.now() - Date.parse(cache.fetchedAt) < FRESH_MS) return cache;
  inflight ??= fetchAll().then(result => (cache = result)).finally(() => { inflight = null; });
  return inflight;
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname === '/api/usage') {
    try {
      const body = JSON.stringify(await usage(url.searchParams.has('force')));
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' }).end(body);
    } catch (error) {
      res.writeHead(502, { 'content-type': 'application/json' }).end(JSON.stringify({ error: String(error.message) }));
    }
    return;
  }
  const path = normalize(join(ROOT, url.pathname === '/' ? 'index.html' : url.pathname));
  if (!path.startsWith(ROOT)) return res.writeHead(403).end();
  let body;
  try { body = await readFile(path); } catch { return res.writeHead(404).end('not found'); }
  res.writeHead(200, { 'content-type': TYPES[extname(path)] ?? 'application/octet-stream' }).end(body);
}).listen(PORT, '127.0.0.1', () => {
  // No fetch at startup: the design drafts (?demo=…) need none, and /api/usage only runs the CLI on request.
  console.log(`Usage Bar → http://localhost:${PORT}`);
});
