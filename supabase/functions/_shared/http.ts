export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export function setting(key: string): string {
  const value = Deno.env.get(key);
  if (!value) throw new HttpError(503, 'Tích hợp máy chủ chưa được cấu hình.');
  return value;
}

export function allowedOrigin(request: Request): string | null {
  const origin = request.headers.get('origin');
  if (!origin) return null;
  const allowed = (Deno.env.get('MINT_ALLOWED_ORIGINS') ?? '').split(',').map((value) => value.trim());
  return allowed.includes(origin) ? origin : null;
}

export function response(body: unknown, status = 200, origin?: string | null): Response {
  const headers = new Headers({ 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', Vary: 'Origin' });
  if (origin) {
    headers.set('Access-Control-Allow-Origin', origin);
    headers.set('Access-Control-Allow-Headers', 'authorization, apikey, content-type, x-client-info, x-supabase-api-version');
    headers.set('Access-Control-Allow-Methods', 'POST, OPTIONS');
  }
  return new Response(status === 204 ? null : JSON.stringify(body), { status, headers });
}

export function errorResponse(error: unknown, origin?: string | null): Response {
  if (error instanceof HttpError) return response({ error: error.message }, error.status, origin);
  console.error('MinT request failed', error instanceof Error ? error.name : 'unknown');
  return response({ error: 'Tạm thời không thể xử lý yêu cầu. Vui lòng thử lại.' }, 500, origin);
}

export function secretMatches(value: string, expected: string): boolean {
  const a = new TextEncoder().encode(value);
  const b = new TextEncoder().encode(expected);
  let difference = a.length ^ b.length;
  for (let i = 0; i < b.length; i++) difference |= (a[i] ?? 0) ^ b[i];
  return difference === 0;
}

export async function limitedForm(request: Request): Promise<FormData> {
  const max = 2 * 1024 * 1024 + 40 * 1024;
  const type = request.headers.get('content-type') ?? '';
  if (!type.startsWith('multipart/form-data;') || !request.body) throw new HttpError(415, 'Biểu mẫu gửi không hợp lệ.');
  if (Number(request.headers.get('content-length')) > max) throw new HttpError(413, 'Ảnh không được vượt quá 2 MB.');
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let length = 0;
  while (true) {
    const result = await reader.read();
    if (result.done) break;
    length += result.value.length;
    if (length > max) {
      await reader.cancel();
      throw new HttpError(413, 'Ảnh không được vượt quá 2 MB.');
    }
    chunks.push(result.value);
  }
  const data = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    data.set(chunk, offset);
    offset += chunk.length;
  }
  try {
    return await new Response(data, { headers: { 'Content-Type': type } }).formData();
  } catch {
    throw new HttpError(400, 'Biểu mẫu gửi không hợp lệ.');
  }
}

export function formText(form: FormData, key: string): string {
  const value = form.get(key);
  return typeof value === 'string' ? value.trim() : '';
}

export function uuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
}
