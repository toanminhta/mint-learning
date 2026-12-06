import { putImage, rpc, verifiedUser } from '../_shared/database.ts';
import { dispatch } from '../_shared/dispatch.ts';
import { imageFormat, sha256 } from '../_shared/email.ts';
import { allowedOrigin, errorResponse, formText, HttpError, limitedForm, response, uuid } from '../_shared/http.ts';

type Reservation = { id: string; status: string; path: string | null; rate_limited?: boolean };
declare const EdgeRuntime: undefined | { waitUntil(promise: Promise<unknown>): void };

Deno.serve(async (request) => {
  const origin = allowedOrigin(request);
  if (request.headers.has('origin') && !origin) return response({ error: 'Nguồn truy cập không được phép.' }, 403);
  if (request.method === 'OPTIONS') return response(null, 204, origin);
  if (request.method !== 'POST') return response({ error: 'Phương thức không được hỗ trợ.' }, 405, origin);
  try {
    const student = await verifiedUser(request);
    const form = await limitedForm(request);
    const id = formText(form, 'request_key');
    const subject = formText(form, 'subject');
    const message = formText(form, 'message');
    const question = formText(form, 'question_id');
    if (!uuid(id) || (question && !uuid(question)) || !subject || subject.length > 150 ||
        message.length < 5 || message.length > 5000) throw new HttpError(400, 'Kiểm tra lại tiêu đề và nội dung câu hỏi.');
    const image = form.get('image');
    let hash: string | null = null;
    if (image !== null) {
      if (!(image instanceof File) || !image.size || image.size > 2 * 1024 * 1024) throw new HttpError(400, 'Chỉ hỗ trợ ảnh PNG/JPEG tối đa 2 MB.');
      const bytes = new Uint8Array(await image.arrayBuffer());
      if (imageFormat(bytes) !== image.type) throw new HttpError(400, 'Nội dung ảnh không đúng định dạng PNG hoặc JPEG.');
      hash = await sha256(bytes);
    }
    const reservation = await rpc<Reservation>('mint_reserve_support', {
      p_student: student, p_key: id, p_subject: subject, p_message: message, p_question: question || null,
      p_mime: image instanceof File ? image.type : null, p_size: image instanceof File ? image.size : null, p_hash: hash,
    });
    if (reservation.rate_limited) throw new HttpError(429, 'Bạn đã gửi nhiều câu hỏi. Vui lòng thử lại sau.');
    let status = reservation.status;
    if (status === 'uploading' && reservation.path && image instanceof File) {
      await putImage(reservation.path, image);
      status = await rpc<string>('mint_ready_support', { p_student: student, p_id: reservation.id });
    }
    if (status === 'queued' || status === 'processing') {
      const task = dispatch(reservation.id).catch(() => console.error('MinT outbox dispatch deferred'));
      if (typeof EdgeRuntime !== 'undefined') EdgeRuntime.waitUntil(task);
      else await task;
    }
    return response({ id: reservation.id, status }, 202, origin);
  } catch (error) {
    return errorResponse(error, origin);
  }
});
