import { useState } from 'react';
import type { FormEvent } from 'react';
import { ArrowUpRight, CircleHelp, Clock3, LockKeyhole, Settings2, ShieldCheck } from 'lucide-react';
import { Link, Navigate } from 'react-router-dom';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Brand, EducationMark } from '../../components/brand';
import { Button, ErrorBox, Field, Loading, Notice, Panel, TextLink } from '../../components/ui';
import { signIn, signInWithPassword, signOut, useSession } from '../../features/authentication/session';
import { rpc } from '../../lib/api';

export function home(role?: string) {
  return role === 'teacher' ? '/teacher/imports' : role === 'super_admin' ? '/admin' : '/student/dashboard';
}

export function Login() {
  const access = useSession();
  const [error, setError] = useState<unknown>(null);
  const [pending, setPending] = useState(false);
  if (!access.ready || access.loadingProfile) return <AccessFrame><Loading /></AccessFrame>;
  if (access.failure) return <AccessFrame><ErrorBox error={access.failure} retry={access.refresh} /></AccessFrame>;
  if (access.account?.status === 'active') return <Navigate to={home(access.account.role)} replace />;
  if (access.session && access.account) return <Navigate to="/access" replace />;

  async function passwordLogin(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    setError(null);
    setPending(true);
    try {
      await signInWithPassword(String(form.get('email') ?? ''), String(form.get('password') ?? ''));
    } catch (cause) {
      setError(cause);
    } finally {
      setPending(false);
    }
  }

  return <AccessFrame>
    <h1>Đăng nhập MinT Learning</h1>
    <p>Dùng Gmail đã xác thực để vào lớp hoặc đăng nhập bằng tài khoản giáo viên được cấp.</p>
    {!access.configured && <Notice>Trang này cần URL và khóa công khai của Supabase để bật đăng nhập.</Notice>}
    {access.session && !access.verified && <Notice>Hãy dùng Gmail đã xác thực bằng Google hoặc tài khoản giáo viên được cấp quyền.</Notice>}
    {access.callbackError && <Notice>{access.callbackError}</Notice>}
    <ErrorBox error={error} />
    {access.configured && <Button className="login-button" disabled={pending} onClick={() => {
      setError(null);
      setPending(true);
      void signIn().catch((cause: unknown) => { setError(cause); setPending(false); });
    }}><GoogleMark />Đăng nhập bằng Google<ArrowUpRight size={17} /></Button>}
    {access.configured && !access.session && <details className="options-disclosure">
      <summary>Giáo viên đăng nhập bằng mật khẩu</summary>
      <form className="stack" onSubmit={passwordLogin}>
        <Field label="Email giáo viên"><input name="email" type="email" autoComplete="username" required /></Field>
        <Field label="Mật khẩu"><input name="password" type="password" autoComplete="current-password" required /></Field>
        <Button type="submit" disabled={pending}>Đăng nhập bằng mật khẩu</Button>
      </form>
    </details>}
    {!access.configured && <TextLink to="/teacher/imports">Xem trước công cụ đọc tệp</TextLink>}
    {access.session && <Button variant="text" onClick={() => { void signOut().catch(setError); }}>Đăng xuất</Button>}
    <Link className="privacy-link" to="/privacy">Chính sách quyền riêng tư</Link>
  </AccessFrame>;
}
function GoogleMark() {
  return <svg aria-hidden="true" viewBox="0 0 24 24" width="18" height="18">
    <path fill="#4285F4" d="M21.7 12.2c0-.7-.1-1.3-.2-2H12v3.7h5.5a4.7 4.7 0 0 1-2 3v2.3h3.2c1.9-1.7 3-4.1 3-7Z"/>
    <path fill="#34A853" d="M12 22c2.7 0 5-.9 6.7-2.8l-3.2-2.4A6.1 6.1 0 0 1 6.2 14H2.9v2.5A10 10 0 0 0 12 22Z"/>
    <path fill="#FBBC05" d="M6.2 14a6 6 0 0 1 0-4V7.5H2.9a10 10 0 0 0 0 9l3.3-2.5Z"/>
    <path fill="#EA4335" d="M12 6c1.5 0 2.8.5 3.8 1.5l2.8-2.9A10 10 0 0 0 2.9 7.5L6.2 10A6 6 0 0 1 12 6Z"/>
  </svg>;
}
function AccessFrame({ children }: { children: React.ReactNode }) {
  return <main className="auth-shell">
    <section className="auth-side"><Link to="/"><Brand /></Link>
      <EducationMark /><div><span className="auth-label"><ShieldCheck size={17} /> Không gian học tập riêng theo lớp</span>
      <h2>Luyện tập và kiểm tra<br />Khoa học tự nhiên</h2></div>
    </section><section className="auth-content">{children}</section>
  </main>;
}
const enrollment = z.object({ full_name: z.string().trim().min(2, 'Nhập họ và tên.').max(100),
  code: z.string().trim().regex(/^[a-f0-9]{14}$/i, 'Kiểm tra mã 14 ký tự giáo viên cung cấp.') });
type Entry = z.infer<typeof enrollment>;
export function Access() {
  const { account, ready, loadingProfile, failure, refresh } = useSession();
  const [error, setError] = useState<unknown>(null);
  const form = useForm<Entry>({ resolver: zodResolver(enrollment), defaultValues: { full_name: '', code: '' } });
  if (!ready || loadingProfile) return <AccessFrame><Loading /></AccessFrame>;
  if (failure) return <AccessFrame><ErrorBox error={failure} retry={refresh} /></AccessFrame>;
  if (!account) return <Navigate to="/login" replace />;
  if (account.status === 'active') return <Navigate to={home(account.role)} replace />;
  const blocked = account.status !== 'pending';
  const waiting = account.enrollment_status === 'pending';
  return <AccessFrame>
    <div className="auth-indicator">{blocked ? <LockKeyhole size={24} /> : <Clock3 size={24} />}</div>
    <h1>{blocked ? 'Tài khoản đã hạn chế' : waiting ? 'Đang chờ giáo viên duyệt' : 'Tham gia lớp học'}</h1>
    <p>{blocked ? 'Hãy liên hệ giáo viên hoặc quản trị viên để được cấp lại quyền.' : waiting
      ? 'Bạn có thể vào lớp sau khi giáo viên chấp nhận yêu cầu.' : 'Điền họ tên và mã tham gia lớp do giáo viên cung cấp.'}</p>
    {!blocked && !waiting && <form className="stack" onSubmit={form.handleSubmit(async (values) => {
      setError(null);
      try {
        const result = await rpc<{ error?: string }>('mint_enroll', { p_full_name: values.full_name, p_code: values.code });
        if (result.error) throw new Error(result.error);
        refresh();
      } catch (cause) { setError(cause); }
    })}>
      {account.enrollment_status === 'rejected' && <Notice>Yêu cầu trước đã bị từ chối. Bạn có thể gửi yêu cầu mới.</Notice>}
      <Field label="Họ và tên" hint={form.formState.errors.full_name?.message}><input autoComplete="name" {...form.register('full_name')} /></Field>
      <Field label="Mã tham gia lớp" hint={form.formState.errors.code?.message}><input maxLength={14} autoComplete="off" {...form.register('code')} /></Field>
      <Button type="submit" disabled={form.formState.isSubmitting}>Gửi yêu cầu tham gia</Button>
    </form>}
    <ErrorBox error={error} />
    {waiting && <Button variant="secondary" onClick={refresh}>Kiểm tra lại trạng thái</Button>}
    <Button variant="text" onClick={() => { void signOut().catch(setError); }}>Đăng xuất</Button>
  </AccessFrame>;
}
export function Setup() {
  return <Panel className="setup-panel" icon={Settings2} title="Cần kết nối Supabase">
    <p>Cấu hình dự án Supabase để đăng nhập và truy cập dữ liệu của lớp.</p>
    <TextLink to="/login">Mở trang đăng nhập</TextLink>
  </Panel>;
}
export function Privacy() {
  return <AccessFrame>
    <div className="auth-indicator"><CircleHelp size={23} /></div><h1>Quyền riêng tư</h1>
    <div className="privacy-copy"><p>MinT Learning lưu họ tên, Gmail đã xác thực, lớp và kết quả làm bài để quản lý quyền truy cập và theo dõi việc luyện tập.</p>
      <p>Khi gửi thắc mắc, hệ thống chuyển họ tên, lớp, Gmail, nội dung, ngữ cảnh câu hỏi và ảnh đính kèm đã chọn qua nhà cung cấp email đến giáo viên phụ trách. Giáo viên trả lời trực tiếp vào Gmail của bạn.</p>
      <p>Đăng nhập Google sử dụng thông tin định danh cơ bản. Hãy liên hệ giáo viên phụ trách để yêu cầu xem, chỉnh sửa hoặc xóa dữ liệu theo chính sách của đơn vị quản lý lớp.</p></div>
    <TextLink to="/login">Về trang đăng nhập</TextLink>
  </AccessFrame>;
}
