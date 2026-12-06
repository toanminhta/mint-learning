import { describe, expect, it, vi } from 'vitest';
import { imageFormat, ResendEmailProvider } from '../../supabase/functions/_shared/email';
import type { EmailJob } from '../../supabase/functions/_shared/email';

const job: EmailJob = {
  id: '11111111-1111-4111-8111-111111111111', token: 'not-a-real-lease',
  student_name: 'Học sinh kiểm thử', class_name: '7A1', recipient: 'mint-fixture-teacher-0@gmail.com',
  reply_to: 'mint-fixture-student-9@gmail.com', subject: 'Hỏi về bài làm', message: '<b>Giữ nguyên như văn bản</b>',
  created_at: '2026-12-05T01:00:00Z', attachment: null,
  context: { activity_id: 'selected', title: 'Bộ tài liệu kiểm thử', attempt_id: 'owned', position: 3, prompt: 'Nội dung được xem' },
};

describe('Resend provider contract with local mock transport', () => {
  it('sends plain text using a stable key, trusted recipient and verified Reply-To', async () => {
    const fetchMock = vi.fn<typeof fetch>().mockImplementation(async () => Response.json({ id: 'test-only-id' }, { status: 200 }));
    const service = new ResendEmailProvider({ from: 'MinT Learning <local@example.invalid>', apiKey: 'test-only' }, fetchMock);
    const expected = { providerId: 'test-only-id', retry: false, reason: null };
    expect(await service.send(job)).toEqual(expected);
    expect(await service.send(job)).toEqual(expected);
    const first = fetchMock.mock.calls[0][1];
    const second = fetchMock.mock.calls[1][1];
    const body = JSON.parse(String(first?.body));
    expect(new Headers(first?.headers).get('Idempotency-Key')).toBe(new Headers(second?.headers).get('Idempotency-Key'));
    expect(body.to).toEqual([job.recipient]);
    expect(body.reply_to).toBe(job.reply_to);
    expect(body.text).toContain(job.message);
    expect(body.text).toContain('Câu 3: Nội dung được xem');
    expect(body).not.toHaveProperty('html');
    expect(body).not.toHaveProperty('answer');
  });

  it.each([[429, 'rate_limit_exceeded', true],[503, 'internal_error', true],
    [409, 'concurrent_idempotent_requests', true],[409, 'invalid_idempotent_request', false],[422, 'validation_error', false]])(
    'classifies status %s with error %s', async (status, name, retry) => {
      const provider = new ResendEmailProvider({ from: 'local@example.invalid', apiKey: 'local-only' },
        async () => Response.json({ name }, { status }));
      expect(await provider.send(job)).toEqual({ providerId: null, retry, reason: 'resend_' + status });
    });

  it('requires an image signature and reports unreachable transports', async () => {
    const provider = new ResendEmailProvider({ from: 'local@example.invalid', apiKey: 'local-only' }, async () => { throw new Error(); });
    expect((await provider.send(job)).retry).toBe(true);
    expect(imageFormat(new TextEncoder().encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>'))).toBeNull();
    expect(imageFormat(new Uint8Array([255, 216, 255, 255, 255, 255, 255, 217]))).toBe('image/jpeg');
  });
});
