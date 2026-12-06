import { createContext, useContext, useEffect, useState } from 'react';
import type { ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import { useQueryClient } from '@tanstack/react-query';
import { client, supabase, useData } from '../../lib/api';
import type { Account } from '../../lib/domain';

type SessionState = {
  ready: boolean; session: Session | null; account: Account | null; verified: boolean; configured: boolean;
  loadingProfile: boolean; failure: Error | null; callbackError: string; refresh: () => void;
};
const SessionContext = createContext<SessionState | null>(null);

async function oauthCallback(): Promise<string> {
  const current = new URL(window.location.href);
  const code = current.searchParams.get('code');
  const failed = current.searchParams.has('error') || current.searchParams.has('error_description');
  if (!code && !failed) return '';
  for (const key of ['code', 'error', 'error_description', 'error_code']) current.searchParams.delete(key);
  history.replaceState(history.state, '', current);
  if (failed) return 'Đăng nhập Google chưa hoàn tất. Vui lòng thử lại.';
  if (!supabase || !code) return '';
  const { error } = await supabase.auth.exchangeCodeForSession(code);
  return error ? 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại bằng Google.' : '';
}

let initialized: Promise<string> | undefined;
export function SessionProvider({ children }: { children: ReactNode }) {
  const cache = useQueryClient();
  const [state, setState] = useState({ ready: !supabase, session: null as Session | null, callbackError: '' });
  useEffect(() => {
    if (!supabase) return;
    const auth = supabase.auth;
    let live = true;
    let previous: string | null = null;
    let callbackReady = false;
    const { data: { subscription } } = auth.onAuthStateChange((_event, session) => {
      if (!live || !callbackReady) return;
      const updated = session?.user.id ?? null;
      if (previous && previous !== updated) cache.clear();
      previous = updated;
      setState((value) => ({ ...value, session }));
    });
    initialized ??= oauthCallback();
    void initialized.then(async (callbackError) => {
      const { data } = await auth.getSession();
      if (!live) return;
      previous = data.session?.user.id ?? null;
      callbackReady = true;
      setState({ ready: true, session: data.session, callbackError });
    }).catch(() => {
      if (live) setState({ ready: true, session: null, callbackError: 'Dịch vụ đăng nhập chưa phản hồi. Hãy tải lại trang.' });
    });
    return () => { live = false; subscription.unsubscribe(); };
  }, [cache]);
  const profile = useData<Account | { verified: false }>(['session', state.session?.user.id], 'mint_session', {}, state.ready && Boolean(state.session), 30_000);
  const account = profile.data?.verified ? profile.data : null;
  return <SessionContext.Provider value={{
    ...state, configured: Boolean(supabase), account, verified: Boolean(account), loadingProfile: Boolean(state.session) && profile.isPending,
    failure: profile.error, refresh: () => { void profile.refetch(); },
  }}>{children}</SessionContext.Provider>;
}

export function useSession(): SessionState {
  const value = useContext(SessionContext);
  if (!value) throw new Error('SessionProvider is required');
  return value;
}
export async function signIn() {
  const redirect = new URL(window.location.href);
  redirect.search = '';
  redirect.hash = '';
  const { error } = await client().auth.signInWithOAuth({ provider: 'google', options: {
    redirectTo: redirect.href,
    queryParams: { prompt: 'select_account' },
  } });
  if (error) throw new Error('Chưa thể mở đăng nhập Google.');
}
export async function signInWithPassword(email: string, password: string) {
  const { error } = await client().auth.signInWithPassword({ email: email.trim(), password });
  if (error?.code === 'email_not_confirmed') throw new Error('Hãy xác nhận email trước khi đăng nhập.');
  if (error?.code === 'invalid_credentials') throw new Error('Email hoặc mật khẩu không đúng.');
  if (error) throw new Error('Chưa thể đăng nhập. Vui lòng thử lại.');
}
export async function signOut() {
  const { error } = await client().auth.signOut({ scope: 'local' });
  if (error) throw new Error('Không thể đăng xuất. Vui lòng thử lại.');
}
