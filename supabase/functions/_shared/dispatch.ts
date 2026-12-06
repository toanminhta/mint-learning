import { readImage, rpc } from './database.ts';
import { ResendEmailProvider, sha256 } from './email.ts';
import type { EmailJob, EmailProvider, EmailResult } from './email.ts';
import { setting } from './http.ts';

async function sendOne(job: EmailJob, provider: EmailProvider): Promise<void> {
  let outcome: EmailResult;
  try {
    const bytes = job.attachment ? new Uint8Array(await readImage(job.attachment.path)) : undefined;
    if (bytes && job.attachment && (bytes.length !== job.attachment.size_bytes || await sha256(bytes) !== job.attachment.sha256)) {
      outcome = { providerId: null, retry: false, reason: 'attachment_mismatch' };
    } else {
      outcome = await provider.send(job, bytes);
    }
  } catch {
    outcome = { providerId: null, retry: true, reason: 'attachment_unavailable' };
  }
  await rpc<boolean>('mint_finish_email', {
    p_id: job.id, p_token: job.token, p_provider: outcome.providerId, p_retry: outcome.retry, p_error: outcome.reason,
  });
}

export async function dispatch(id: string | null = null): Promise<number> {
  const provider = new ResendEmailProvider({ apiKey: setting('RESEND_API_KEY'), from: setting('MINT_EMAIL_FROM') });
  const jobs = await rpc<EmailJob[]>('mint_claim_email', { p_id: id });
  const completed = await Promise.allSettled(jobs.map((job) => sendOne(job, provider)));
  if (completed.some((result) => result.status === 'rejected')) throw new Error('outbox_write_failure');
  return jobs.length;
}
