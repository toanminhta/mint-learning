import { createClient, FunctionsHttpError } from '@supabase/supabase-js';
import { useQuery, useMutation, useQueryClient } from '@tanstack/react-query';
import type { QueryKey, UseQueryOptions } from '@tanstack/react-query';

const url = import.meta.env.VITE_SUPABASE_URL?.trim();
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
export const supabase = url && key ? createClient(url, key, {
  auth: { flowType: 'pkce', detectSessionInUrl: false, persistSession: true, autoRefreshToken: true },
}) : null;

export function client() {
  if (!supabase) throw new Error('Cần kết nối Supabase để lưu dữ liệu.');
  return supabase;
}

export async function rpc<T>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await client().rpc(name, args);
  if (error) {
    if (name === 'mint_session' && error.code === 'PGRST202') {
      throw new Error('Chưa tìm thấy cơ sở dữ liệu MinT Learning. Hãy chạy supabase/bootstrap.sql trên dự án đã cấu hình.');
    }
    const message = /[À-ỹ]/u.test(error.message) ? error.message :
      error.code === '23505' ? 'Mục này đã tồn tại.' :
      error.code === '23514' || error.code === '23502' ? 'Vui lòng kiểm tra lại thông tin và giới hạn của biểu mẫu.' :
      'Tạm thời không thể truy cập dữ liệu. Vui lòng thử lại.';
    throw new Error(message);
  }
  return data as T;
}
export async function upload(bucket: string, path: string, data: Blob, mime: string, recover = false) {
  const storage = client().storage.from(bucket);
  const body = data.type === mime ? data : data.slice(0, data.size, mime);
  const { error } = await storage.upload(path, body, { contentType: mime, upsert: false, cacheControl: '0' });
  if (!error) return;
  if (recover) {
    const existing = await storage.info(path);
    if (!existing.error && existing.data.size === data.size) return;
  }
  throw new Error('Không tải được tệp. Kiểm tra kết nối, quyền truy cập và định dạng rồi thử lại.');
}
export async function signedUrl(bucket: string, path: string, download = false) {
  const { data, error } = await client().storage.from(bucket).createSignedUrl(path, 90, { download });
  if (error) throw new Error('Không thể mở tệp riêng tư này.');
  return data.signedUrl;
}
export async function sendSupport(form: FormData): Promise<{ id: string; status: string }> {
  const { data, error } = await client().functions.invoke('send-support-request', { body: form });
  if (error instanceof FunctionsHttpError) {
    const payload = await error.context.json().catch(() => null) as { error?: string } | null;
    throw new Error(payload?.error ?? 'Dịch vụ gửi hiện không khả dụng. Vui lòng thử lại.');
  }
  if (error) throw new Error('Mất kết nối khi gửi. Bạn có thể thử lại với cùng nội dung.');
  return data as { id: string; status: string };
}
export function useData<T>(queryKey: QueryKey, name: string, args: Record<string, unknown> = {}, enabled = true,
  refresh?: number | false | Pick<UseQueryOptions<T>, 'refetchInterval' | 'refetchOnMount'>) {
  const options = typeof refresh === 'object' ? refresh : { refetchInterval: refresh };
  return useQuery({ queryKey, queryFn: () => rpc<T>(name, args), enabled: enabled && Boolean(supabase), ...options });
}
export function useRpcAction<T = void, A extends Record<string, unknown> = Record<string, unknown>>(name: string, keys: QueryKey[] = []) {
  const cache = useQueryClient();
  return useMutation({ mutationFn: (args: A) => rpc<T>(name, args),
    onSuccess: async () => { await Promise.all(keys.map((key) => cache.invalidateQueries({ queryKey: key }))); },
  });
}

export function errMessage(error: unknown): string {
  return error instanceof Error ? error.message : 'Thao tác chưa hoàn tất.';
}
