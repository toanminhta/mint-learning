import { HttpError, setting, uuid } from './http.ts';

function serverHeaders(): Record<string, string> {
  const key = setting('SUPABASE_SERVICE_ROLE_KEY');
  return { apikey: key, Authorization: 'Bearer ' + key };
}

function endpoint(path: string): string {
  return setting('SUPABASE_URL').replace(/\/$/, '') + path;
}

export async function verifiedUser(request: Request): Promise<string> {
  const authorization = request.headers.get('authorization') ?? '';
  if (!/^Bearer [^\s]+$/i.test(authorization)) throw new HttpError(401, 'Vui lòng đăng nhập lại.');
  const auth = await fetch(endpoint('/auth/v1/user'), {
    headers: { ...serverHeaders(), Authorization: authorization },
    signal: AbortSignal.timeout(8000),
  });
  if (!auth.ok) throw new HttpError(auth.status >= 500 ? 503 : 401, 'Không xác thực được phiên đăng nhập.');
  const user = await auth.json() as { id?: string };
  if (!user.id || !uuid(user.id)) throw new HttpError(401, 'Phiên đăng nhập không hợp lệ.');
  return user.id;
}

export async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
  const result = await fetch(endpoint('/rest/v1/rpc/' + fn), {
    method: 'POST',
    headers: { ...serverHeaders(), 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(12000),
  });
  if (!result.ok) {
    const error = await result.json().catch(() => ({})) as { code?: string; message?: string };
    if (error.code === '42501' || error.code === 'P0001') {
      throw new HttpError(error.code === '42501' ? 403 : 400, error.message ?? 'Yêu cầu không hợp lệ.');
    }
    throw new HttpError(503, 'Dịch vụ dữ liệu tạm thời không phản hồi.');
  }
  return await result.json() as T;
}

function storagePath(path: string, read: boolean): string {
  return '/storage/v1/object/' + (read ? 'authenticated/' : '') + 'mint-support/' +
    path.split('/').map(encodeURIComponent).join('/');
}

export async function putImage(path: string, file: File): Promise<void> {
  const result = await fetch(endpoint(storagePath(path, false)), {
    method: 'POST',
    headers: { ...serverHeaders(), 'Content-Type': file.type, 'x-upsert': 'false' },
    body: file,
    signal: AbortSignal.timeout(15000),
  });
  if (result.ok) return;
  // A concurrent retry may have already uploaded this immutable path.
  const error = await result.json().catch(() => ({})) as { statusCode?: string | number; error?: string };
  if (result.status === 409 || Number(error.statusCode) === 409 || error.error === 'Duplicate') return;
  throw new HttpError(503, 'Chưa tải được ảnh. Thử gửi lại để tiếp tục yêu cầu này.');
}

export async function readImage(path: string): Promise<Uint8Array> {
  const result = await fetch(endpoint(storagePath(path, true)), { headers: serverHeaders(), signal: AbortSignal.timeout(10000) });
  if (!result.ok) throw new Error('attachment_unavailable');
  return new Uint8Array(await result.arrayBuffer());
}
