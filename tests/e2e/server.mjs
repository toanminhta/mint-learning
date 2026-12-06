import { createServer } from 'node:http';
import { createReadStream, existsSync, statSync } from 'node:fs';
import { extname, relative, resolve, sep } from 'node:path';
import { pathToFileURL } from 'node:url';

const root = resolve('dist');
const base = '/mint-learning/';
const mime = { '.js': 'text/javascript', '.mjs': 'text/javascript', '.html': 'text/html; charset=utf-8',
  '.css': 'text/css', '.svg': 'image/svg+xml', '.woff2': 'font/woff2',
  '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  '.xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' };

export function mintTestServer() {
  return createServer((request, response) => {
    const path = new URL(request.url, 'http://localhost').pathname;
    if (!path.startsWith(base)) { response.writeHead(404).end(); return; }
    let file;
    try {
      file = resolve(root, decodeURIComponent(path.slice(base.length) || 'index.html'));
    } catch {
      response.writeHead(400).end(); return;
    }
    if (relative(root, file).startsWith('..' + sep) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end(); return;
    }
    response.writeHead(200, { 'Content-Type': mime[extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-store' });
    createReadStream(file).pipe(response);
  });
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  mintTestServer().listen(Number(process.env.MINT_TEST_PORT ?? '4173'), '127.0.0.1',
    () => console.log('Local MinT Learning verification server ready.'));
}
