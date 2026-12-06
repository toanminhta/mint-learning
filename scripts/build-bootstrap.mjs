import { readdir, readFile, writeFile } from 'node:fs/promises';

const migrations = new URL('../supabase/migrations/', import.meta.url);
const output = new URL('../supabase/bootstrap.sql', import.meta.url);
const files = (await readdir(migrations)).filter((file) => /^\d+_.+\.sql$/.test(file)).sort();
if (!files.length) throw new Error('Không tìm thấy migration cho MinT Learning.');

const sql = await Promise.all(files.map(async (file) => {
  const content = (await readFile(new URL(file, migrations), 'utf8')).replaceAll('\r\n', '\n').trimEnd();
  return '-- ' + file + '\n' + content;
}));

const bootstrap = [
  '-- Cài đặt MinT Learning trên một dự án Supabase mới.',
  '-- Chạy cả tệp trong SQL Editor. Tệp được tạo từ supabase/migrations.',
  '-- Cập nhật bằng npm run db:bootstrap.',
  '',
  'begin;',
  '',
  'do $bootstrap$',
  'begin',
  "  if pg_catalog.to_regnamespace('mint') is not null then",
  "    raise exception 'Schema mint đã tồn tại. Hãy kiểm tra lịch sử migration trước khi cài đặt.';",
  '  end if;',
  'end;',
  '$bootstrap$;',
  '',
  sql.join('\n\n'),
  '',
  "notify pgrst, 'reload schema';",
  'commit;',
  '',
].join('\n');

if (process.argv.includes('--check')) {
  const current = (await readFile(output, 'utf8')).replaceAll('\r\n', '\n');
  if (current !== bootstrap) throw new Error('bootstrap.sql chưa đồng bộ. Chạy npm run db:bootstrap.');
  console.log('bootstrap.sql khớp với ' + files.length + ' migration.');
} else {
  await writeFile(output, bootstrap);
  console.log('Đã tạo supabase/bootstrap.sql từ ' + files.length + ' migration.');
}
