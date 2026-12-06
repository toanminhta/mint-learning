import { useEffect, useRef, useState, createContext, useContext, useId, isValidElement, cloneElement } from 'react';
import type { ReactNode, ButtonHTMLAttributes } from 'react';
import { AlertCircle, Check, FolderOpen, LoaderCircle, X, ArrowRight } from 'lucide-react';
import type { LucideIcon } from 'lucide-react';
import { Link } from 'react-router-dom';
import { errMessage } from '../lib/api';

export function Button({ variant = 'primary', className = '', ...props }: ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: 'primary' | 'secondary' | 'text' | 'danger';
}) {
  return <button type="button" className={'button button-' + variant + ' ' + className} {...props} />;
}
export function ButtonLink({ to, children, secondary = false }: { to: string; children: ReactNode; secondary?: boolean }) {
  return <Link className={'button button-' + (secondary ? 'secondary' : 'primary')} to={to}>{children}</Link>;
}
export function IconButton({ label, children, ...props }: ButtonHTMLAttributes<HTMLButtonElement> & { label: string }) {
  return <button type="button" className="icon-button" aria-label={label} title={label} {...props}>{children}</button>;
}
export function Empty({ title, children, icon: Icon = FolderOpen, action }: {
  title: string; children?: ReactNode; icon?: LucideIcon; action?: ReactNode;
}) {
  return <div className="empty">
    <span className="empty-icon"><Icon size={22} strokeWidth={1.75} /></span>
    <strong>{title}</strong>
    {children && <p>{children}</p>}
    {action}
  </div>;
}
export function Loading({ label = 'Đang tải dữ liệu…' }: { label?: string }) {
  return <div className="skeleton-list" role="status" aria-label={label}><span /><span /><span /></div>;
}
export function ErrorBox({ error, retry }: { error: unknown; retry?: () => void }) {
  if (!error) return null;
  return <div className="inline-error" role="alert"><AlertCircle size={17} /><span>{errMessage(error)}</span>
    {retry && <Button variant="text" onClick={retry}>Thử lại</Button>}</div>;
}
export function Notice({ children }: { children: ReactNode }) {
  return <div className="notice" role="status"><AlertCircle size={17} /><div>{children}</div></div>;
}
export function PageHeading({ title, children, action }: { title: string; children?: ReactNode; action?: ReactNode }) {
  return <div className="page-heading"><div><h1>{title}</h1>{children && <p>{children}</p>}</div>{action}</div>;
}
export function Panel({ title, description, icon: Icon, action, children, className = '' }: {
  title?: string; description?: string; icon?: LucideIcon; action?: ReactNode; children: ReactNode; className?: string;
}) {
  return <section className={'panel ' + className}>
    {title && <header className="panel-heading"><div className="panel-title">{Icon && <span className="panel-icon"><Icon size={19} strokeWidth={1.9} /></span>}
      <div><h2>{title}</h2>{description && <p>{description}</p>}</div></div>{action}</header>}
    {children}
  </section>;
}
export function Stat({ label, value, icon: Icon, tone = 'mint', foot }: {
  label: string; value: ReactNode; icon: LucideIcon; tone?: 'mint' | 'blue' | 'amber' | 'violet'; foot?: string;
}) {
  return <div className="stat"><div className="stat-copy"><small>{label}</small><strong>{value}</strong>{foot && <span>{foot}</span>}</div>
    <span className={'stat-icon tone-' + tone}><Icon size={21} strokeWidth={1.8} /></span>
  </div>;
}
export function Status({ tone = 'neutral', children }: { tone?: 'neutral' | 'success' | 'warning' | 'error' | 'info'; children: ReactNode }) {
  return <span className={'status status-' + tone}><span />{children}</span>;
}
export function Field({ label, htmlFor, hint, children }: { label: string; htmlFor?: string; hint?: string; children: ReactNode }) {
  const generated = useId();
  const control = isValidElement<{ id?: string; 'aria-describedby'?: string }>(children) ? children : null;
  const id = htmlFor ?? control?.props.id ?? generated;
  const hintId = id + '-hint';
  const description = [control?.props['aria-describedby'], hint && hintId].filter(Boolean).join(' ');
  return <div className="field"><label htmlFor={id}>{label}</label>
    {control ? cloneElement(control, { id, 'aria-describedby': description || undefined }) : children}
    {hint && <small id={hintId}>{hint}</small>}
  </div>;
}
export function Dialog({ title, children, close, wide = false }: { title: string; children: ReactNode; close: () => void; wide?: boolean }) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const dialog = ref.current;
    if (!dialog) return;
    dialog.showModal();
    return () => dialog.close();
  }, []);
  return <dialog ref={ref} className={'modal' + (wide ? ' modal-wide' : '')} aria-label={title} onCancel={(event) => { event.preventDefault(); close(); }}
    onClick={(event) => { if (event.currentTarget === event.target) {
      const bounds = event.currentTarget.getBoundingClientRect();
      if (event.clientX < bounds.left || event.clientX > bounds.right || event.clientY < bounds.top || event.clientY > bounds.bottom) close();
    } }}>
    <header className="modal-head"><h2>{title}</h2><IconButton label="Đóng" onClick={close}><X size={21} /></IconButton></header>
    <div className="modal-body">{children}</div>
  </dialog>;
}
export function Confirm({ title, children, onConfirm, onClose, pending, confirmLabel = 'Xác nhận', danger = false, error }: {
  title: string; children: ReactNode; onConfirm: () => void; onClose: () => void; pending?: boolean;
  confirmLabel?: string; danger?: boolean; error?: unknown;
}) {
  return <Dialog title={title} close={() => { if (!pending) onClose(); }}>
    <div className="modal-copy">{children}</div><ErrorBox error={error} />
    <div className="form-actions"><Button variant="secondary" disabled={pending} onClick={onClose}>Quay lại</Button>
      <Button variant={danger ? 'danger' : 'primary'} disabled={pending} onClick={onConfirm}>
        {pending && <LoaderCircle className="spin" size={16} />}{confirmLabel}</Button></div>
  </Dialog>;
}
export function Progress({ value, label }: { value: number; label: string }) {
  return <div className="progress" role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(value)}>
    <span style={{ width: Math.min(100, Math.max(0, value)) + '%' }} />
  </div>;
}
const ToastContext = createContext<(message: string, error?: boolean) => void>(() => {});
export function useToast() { return useContext(ToastContext); }
export function ToastProvider({ children }: { children: ReactNode }) {
  const [toast, setToast] = useState<{ message: string; error: boolean } | null>(null);
  const timer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(timer.current), []);
  return <ToastContext.Provider value={(message, error = false) => {
    setToast({ message, error });
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => setToast(null), 4800);
  }}>
    {children}
    {toast && <div className={'toast' + (toast.error ? ' toast-error' : '')} role={toast.error ? 'alert' : 'status'}>
      {toast.error ? <AlertCircle size={20} /> : <Check size={20} />}<span>{toast.message}</span>
      <IconButton label="Đóng thông báo" onClick={() => setToast(null)}><X size={16} /></IconButton>
    </div>}
  </ToastContext.Provider>;
}
export function TextLink({ to, children }: { to: string; children: ReactNode }) {
  return <Link className="text-link" to={to}>{children}<ArrowRight size={15} /></Link>;
}
