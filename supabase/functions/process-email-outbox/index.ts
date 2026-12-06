import { rpc } from '../_shared/database.ts';
import { dispatch } from '../_shared/dispatch.ts';
import { errorResponse, response, secretMatches, setting } from '../_shared/http.ts';

Deno.serve(async (request) => {
  if (request.method !== 'POST') return response({ error: 'Phương thức không được hỗ trợ.' }, 405);
  try {
    const expected = setting('MINT_WORKER_SECRET');
    if (!secretMatches(request.headers.get('authorization') ?? '', 'Bearer ' + expected)) return response({ error: 'Từ chối truy cập.' }, 403);
    const maintenance = await rpc<Record<string, number>>('mint_maintenance', {});
    const processed = await dispatch();
    return response({ processed, ...maintenance });
  } catch (error) {
    return errorResponse(error);
  }
});
