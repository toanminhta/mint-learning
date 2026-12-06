import { useCallback, useEffect, useRef, useState } from 'react';
import { rpc } from '../../lib/api';
import type { Answer, Attempt } from '../../lib/domain';

type Entry = { answer: Answer; asset: string | null; expected: number; sequence: number };
type Queue = Record<string, Entry>;
type Receipt = { revision?: number; closed?: boolean; conflict?: boolean };
type SyncResult = 'saved' | 'pending' | 'closed' | 'conflict';

function restore(key: string, attempt: Attempt): Queue {
  try {
    const raw = window.sessionStorage.getItem(key);
    if (!raw) return {};
    const entry = JSON.parse(raw) as { expiry: number; queue: Queue };
    if (entry.expiry <= Date.now()) { window.sessionStorage.removeItem(key); return {}; }
    const ids = new Set(attempt.questions.map((question) => question.id));
    return Object.fromEntries(Object.entries(entry.queue).filter(([id, pending]) =>
      ids.has(id) && typeof pending.sequence === 'number' && Number.isInteger(pending.expected)));
  } catch { return {}; }
}
function persist(key: string, queue: Queue) {
  try {
    if (!Object.keys(queue).length) window.sessionStorage.removeItem(key);
    else window.sessionStorage.setItem(key, JSON.stringify({ expiry: Date.now() + 48 * 60 * 60 * 1000, queue }));
  } catch { /* The working answers remain in memory if browser storage is unavailable. */ }
}

export function useAttemptSync(attempt: Attempt, accountId: string, onClose: () => void) {
  const key = 'mint-attempt/' + accountId + '/' + attempt.id;
  const [initial] = useState(() => restore(key, attempt));
  const [queue, setQueue] = useState<Queue>(initial);
  const pending = useRef(queue);
  const [known, setKnown] = useState(() => Object.fromEntries(attempt.questions.map((q) => [
    q.id, { answer: q.answer, asset: q.answer_asset, expected: q.revision, sequence: 0 },
  ])));
  const latest = useRef(known);
  const seq = useRef(Date.now());
  const inFlight = useRef<Promise<SyncResult> | null>(null);
  const blocked = useRef<{ id: string; revision: number } | null>(null);
  const [conflict, setConflict] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const [saving, setSaving] = useState(false);
  const [offline, setOffline] = useState(!navigator.onLine);
  const [closed, setClosed] = useState(false);

  const write = useCallback((next: Queue) => {
    pending.current = next;
    setQueue(next);
    persist(key, next);
  }, [key]);
  const clear = useCallback(() => {
    write({});
    setClosed(true);
    onClose();
  }, [onClose, write]);
  const change = useCallback((id: string, answer: Answer, asset: string | null) => {
    const base = pending.current[id] ?? latest.current[id];
    if (!base) return;
    write({ ...pending.current, [id]: { answer, asset, expected: base.expected, sequence: ++seq.current } });
  }, [write]);

  const flush = useCallback((): Promise<SyncResult> => {
    if (inFlight.current) return inFlight.current;
    if (blocked.current) return Promise.resolve('conflict');
    if (!Object.keys(pending.current).length) return Promise.resolve('saved');
    if (!navigator.onLine) return Promise.resolve('pending');
    setSaving(true);
    const task = async (): Promise<SyncResult> => {
      try {
        const batch = Object.entries(pending.current);
        for (const [id, entry] of batch) {
          const receipt = await rpc<Receipt>('mint_save_answer', {
            p_attempt: attempt.id, p_question: id, p_answer: entry.answer, p_asset: entry.asset, p_expected: entry.expected,
          });
          if (receipt.closed) { clear(); return 'closed'; }
          if (receipt.conflict) {
            blocked.current = { id, revision: receipt.revision ?? 0 };
            setConflict(true);
            return 'conflict';
          }
          const revision = receipt.revision ?? entry.expected;
          const next = { ...pending.current };
          if (next[id]?.sequence === entry.sequence) delete next[id];
          else if (next[id]) next[id] = { ...next[id], expected: revision };
          latest.current = { ...latest.current, [id]: { ...entry, expected: revision } };
          setKnown(latest.current);
          write(next);
        }
        setError(null);
        return Object.keys(pending.current).length ? 'pending' : 'saved';
      } catch (cause) {
        setError(cause);
        return 'pending';
      } finally {
        inFlight.current = null;
        setSaving(false);
      }
    };
    inFlight.current = task();
    return inFlight.current;
  }, [attempt.id, clear, write]);
  useEffect(() => {
    if (offline || conflict || closed || !Object.keys(queue).length) return;
    const timer = window.setTimeout(() => void flush(), 650);
    return () => window.clearTimeout(timer);
  }, [queue, flush, offline, conflict, closed]);
  useEffect(() => {
    const onOnline = () => { setOffline(false); void flush(); };
    const onOffline = () => setOffline(true);
    const poll = window.setInterval(() => { if (!closed) void flush(); }, 7000);
    window.addEventListener('online', onOnline);
    window.addEventListener('offline', onOffline);
    return () => {
      window.removeEventListener('online', onOnline);
      window.removeEventListener('offline', onOffline);
      window.clearInterval(poll);
    };
  }, [flush, closed]);

  function resolveConflict(restoreLocal: boolean) {
    const check = blocked.current;
    if (!check) return;
    blocked.current = null;
    setConflict(false);
    const next = { ...pending.current };
    if (restoreLocal && next[check.id]) next[check.id] = { ...next[check.id], expected: check.revision };
    else delete next[check.id];
    write(next);
  }

  return { queue, visible: { ...known, ...queue }, flush, change, clear, conflict, resolveConflict, offline, saving, error, closed };
}

export function clearAttemptDraft(accountId: string, id: string) {
  persist('mint-attempt/' + accountId + '/' + id, {});
}
