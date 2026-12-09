import { PGlite } from '@electric-sql/pglite';
import { readdir, readFile } from 'node:fs/promises';

export async function localPostgres({ bootstrap = false } = {}) {
  const db = new PGlite();
  await db.exec(
    'create role anon; create role authenticated; create role service_role; ' +
    'create schema auth; create schema storage;' +
    'create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);' +
    'create table auth.identities(user_id uuid references auth.users on delete cascade,provider text,identity_data jsonb);' +
    "create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;" +
    'create table storage.buckets(id text primary key,name text,public boolean,file_size_limit int,allowed_mime_types text[]);' +
    'create table storage.objects(bucket_id text references storage.buckets,name text,metadata jsonb,owner_id text, primary key(bucket_id,name));' +
    'alter table storage.objects enable row level security;' +
    'grant usage on schema public, auth, storage to anon,authenticated,service_role;' +
    'grant select,insert,delete on storage.objects to authenticated;'
  );
  if (bootstrap) {
    try {
      await db.exec(await readFile(new URL('../../supabase/bootstrap.sql', import.meta.url), 'utf8'));
      return db;
    } catch (error) {
      await db.close();
      throw error;
    }
  }
  const migrations = new URL('../../supabase/migrations/', import.meta.url);
  for (const file of (await readdir(migrations)).filter((file) => file.endsWith('.sql')).sort()) {
    try {
      await db.exec(await readFile(new URL(file, migrations), 'utf8'));
    } catch (error) {
      await db.close();
      throw new Error(file + ' — ' + error.message, { cause: error });
    }
  }
  return db;
}
