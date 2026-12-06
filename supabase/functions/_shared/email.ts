export type Attachment = { path: string; mime: 'image/png' | 'image/jpeg'; size_bytes: number; sha256: string };
export type EmailJob = {
  id: string;
  token: string;
  student_name: string;
  class_name: string;
  reply_to: string;
  recipient: string;
  subject: string;
  message: string;
  created_at: string;
  context: { activity_id: string; title: string; attempt_id: string; position: number; prompt: string } | null;
  attachment: Attachment | null;
};
export type EmailResult = { providerId: string | null; retry: boolean; reason: string | null };
export interface EmailProvider {
  send(job: EmailJob, attachment?: Uint8Array): Promise<EmailResult>;
}

function base64(bytes: Uint8Array): string {
  let binary = '';
  for (let offset = 0; offset < bytes.length; offset += 8192) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
  }
  return btoa(binary);
}

export class ResendEmailProvider implements EmailProvider {
  constructor(private config: { from: string; apiKey: string }, private transport: typeof fetch = fetch) {}

  async send(job: EmailJob, attachment?: Uint8Array): Promise<EmailResult> {
    const context = job.context;
    const time = new Intl.DateTimeFormat('vi-VN', {
      dateStyle: 'short', timeStyle: 'short', timeZone: 'Asia/Ho_Chi_Minh',
    }).format(new Date(job.created_at));
    const title = ('[MinT Learning] Thắc mắc từ ' + job.student_name + ' — ' + job.class_name)
      .replace(/[\r\n]/g, ' ').slice(0, 220);
    const lines = [
      'Bạn vừa nhận được một câu hỏi từ học sinh.',
      '',
      'Họ và tên: ' + job.student_name,
      'Lớp: ' + job.class_name,
      'Gmail: ' + job.reply_to,
    ];
    if (context) {
      lines.push('Bài tập: ' + context.title, 'Mã bài: ' + context.activity_id, 'Lượt làm: ' + context.attempt_id,
        'Câu ' + context.position + ': ' + context.prompt);
    }
    lines.push('', 'Tiêu đề: ' + job.subject, '', job.message, '', 'Thời gian gửi: ' + time,
      'Ảnh đính kèm: ' + (attachment ? 'Có' : 'Không'), '', 'Nhấn Trả lời trong Gmail để gửi phản hồi cho học sinh.');
    const payload = {
      from: this.config.from,
      to: [job.recipient],
      reply_to: job.reply_to,
      subject: title,
      text: lines.join('\n'),
      attachments: attachment ? [{
        filename: job.attachment?.mime === 'image/png' ? 'anh-thac-mac.png' : 'anh-thac-mac.jpg',
        content: base64(attachment),
      }] : undefined,
    };
    try {
      const response = await this.transport('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + this.config.apiKey,
          'Content-Type': 'application/json',
          'Idempotency-Key': 'mint-support/' + job.id,
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(12000),
      });
      const result = await response.json().catch(() => ({})) as { id?: string; name?: string };
      if (response.ok && result.id) return { providerId: result.id, retry: false, reason: null };
      return {
        providerId: null,
        retry: response.ok || response.status === 429 || response.status === 408 || response.status >= 500 ||
          (response.status === 409 && result.name === 'concurrent_idempotent_requests'),
        reason: 'resend_' + response.status,
      };
    } catch {
      return { providerId: null, retry: true, reason: 'network_failure' };
    }
  }
}

export function imageFormat(bytes: Uint8Array): 'image/png' | 'image/jpeg' | null {
  const png = [137,80,78,71,13,10,26,10];
  const iend = [73,69,78,68,174,66,96,130];
  if (bytes.length >= 45 && png.every((byte, index) => bytes[index] === byte) &&
      iend.every((byte, index) => bytes[bytes.length - 8 + index] === byte)) return 'image/png';
  if (bytes.length >= 8 && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255 &&
      bytes[bytes.length - 2] === 255 && bytes[bytes.length - 1] === 217) return 'image/jpeg';
  return null;
}

export async function sha256(bytes: Uint8Array<ArrayBuffer>): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
  return Array.from(hash, (byte) => byte.toString(16).padStart(2, '0')).join('');
}
