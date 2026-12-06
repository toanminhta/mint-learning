import assert from 'node:assert/strict';
import { readdir, readFile, stat } from 'node:fs/promises';
import { join, resolve } from 'node:path';

const dist = resolve('dist');
const index = await readFile(join(dist, 'index.html'), 'utf8');
assert.match(index, /lang="vi"/);
assert.match(index, /src="\.\/assets\/[^"]+/);
assert.doesNotMatch(index, /src="\/assets\//);
for (const name of ['.nojekyll', 'mau-de-word.docx', 'mau-de-excel.xlsx']) {
  assert.ok((await stat(join(dist, name))).isFile(), name + ' is missing');
}
const files = await readdir(dist, { recursive: true });
assert.ok(files.some((name) => name.endsWith('.js')));
const connected = process.argv.includes('--connected');
const backend = process.env.VITE_SUPABASE_URL?.trim();
const key = process.env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
if (connected && (!backend || !key)) {
  throw new Error('Missing public Supabase settings for connected build verification.');
}
let hasConnection = false;
for (const name of files) {
  assert.doesNotMatch(name, /(?:^|[/\\])(?:tests?|\.env|supabase|node_modules)(?:$|[/\\])/i);
  if (!/\.(m?js|html|json|css)$/.test(name)) continue;
  const source = await readFile(join(dist, name), 'utf8');
  if (connected && name.endsWith('.js') && source.includes(backend) && source.includes(key)) hasConnection = true;
  const findings = [/\bsb_secret_[a-z0-9_-]{12,}\b/i, /\bre_[A-Za-z0-9]{12,}\b/,
    /-----BEGIN (?:RSA |EC )?PRIVATE KEY-----/, /mint-fixture-(?:teacher|student)-[0-9]+@gmail\.com/];
  if (findings.some((pattern) => pattern.test(source))) throw new Error('Sensitive-looking or test-only content in ' + name);
}
if (connected) assert.ok(hasConnection, 'The Pages bundle is missing the configured Supabase connection.');
console.log('Verified relative paths, templates, and production asset scope.');
