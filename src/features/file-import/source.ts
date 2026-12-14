import { z } from 'zod';
import { rpc, upload } from '../../lib/api';
import type { ClassRoom, SourceFile } from '../../lib/domain';
import { parseFile } from './parser';
import type { ParsedFile } from './parser';

export const batchLimit = 10;
export type Preview = { key: string; file: File; data: ParsedFile | null; error: unknown };
export const metadata = z.object({
  title: z.string().trim().min(1, 'Nhập tên đề.').max(140, 'Tên đề tối đa 140 ký tự.'),
  grade: z.enum(['6', '7', '8', '9']),
  subject: z.enum(['science', 'physics', 'chemistry', 'biology']),
  topic: z.string().trim().min(1, 'Nhập chủ đề.').max(100, 'Chủ đề tối đa 100 ký tự.'),
  purpose: z.enum(['practice', 'exam', 'assignment', 'bank']),
  difficulty: z.enum(['recognition', 'understanding', 'application', 'advanced']),
  classes: z.array(z.string()).min(1, 'Chọn lớp được phép sử dụng.').max(100, 'Chọn tối đa 100 lớp.'),
});
export type Metadata = z.infer<typeof metadata>;

export function initialMetadata(file: File, rooms: ClassRoom[], replacement?: SourceFile | null): Metadata {
  return {
    title: file.name.replace(/\.[^.]+$/, '').slice(0, 140),
    grade: String(replacement?.grade ?? rooms[0]?.grade ?? 6) as Metadata['grade'],
    subject: replacement?.subject ?? 'science', topic: replacement?.topic ?? '', purpose: replacement?.purpose ?? 'practice',
    difficulty: replacement?.difficulty ?? 'recognition', classes: replacement?.classes.map((item) => item.id) ?? [],
  };
}

export async function readSources(files: File[], replacement?: SourceFile | null) {
  const previews: Preview[] = [];
  for (const file of files) {
    const key = crypto.randomUUID();
    try { previews.push({ key, file, data: await parseFile(file, replacement?.difficulty), error: null }); }
    catch (error) { previews.push({ key, file, data: null, error }); }
  }
  return previews;
}

type Registration = { id: string; source_id: string; path: string };
export type UploadProgress = {
  record?: Registration;
  uploaded?: boolean;
  images?: Map<string, string>;
  staged?: boolean;
};

// Keep one checkpoint per local file, including across retries after a partial upload.
export async function stageSource(preview: Preview, details: Metadata, progress: UploadProgress, replacement?: SourceFile | null) {
  if (!preview.data?.items.length) throw new Error('Chưa nhận diện được câu hỏi trong tệp.');
  progress.record ??= await rpc<Registration>('mint_register_file', {
    p_name: preview.file.name, p_title: details.title, p_grade: Number(details.grade), p_subject: details.subject, p_topic: details.topic,
    p_purpose: details.purpose, p_difficulty: details.difficulty, p_size: preview.file.size, p_classes: details.classes, p_replace: replacement?.id ?? null,
  });
  const record = progress.record;
  if (progress.staged) return record.id;
  if (!progress.uploaded) {
    await upload('mint-source', record.path, preview.file, 'application/octet-stream', true);
    progress.uploaded = true;
  }
  const paths = progress.images ??= new Map<string, string>();
  for (const token of new Set(preview.data.items.flatMap((item) => item.data.assets))) {
    const blob = preview.data.images.get(token);
    if (!blob || paths.has(token)) continue;
    const path = record.id + '/' + crypto.randomUUID() + (blob.type === 'image/png' ? '.png' : '.jpg');
    await upload('mint-assets', path, blob, blob.type, true);
    paths.set(token, path);
  }
  const items = preview.data.items.map((item) => ({ ...item, data: {
    ...item.data, difficulty: item.data.difficulty === (replacement?.difficulty ?? 'recognition') ? details.difficulty : item.data.difficulty,
    assets: item.data.assets.flatMap((asset) => paths.get(asset) ?? []),
  } }));
  await rpc('mint_stage_file', { p_version: record.id, p_items: items, p_warnings: preview.data.warnings });
  progress.staged = true;
  return record.id;
}
