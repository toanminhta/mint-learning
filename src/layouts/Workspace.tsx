import { useEffect, useState } from 'react';
import { NavLink, Link, Outlet, useLocation } from 'react-router-dom';
import {
  Bell, BookOpenCheck, ChevronDown, ChevronRight, ClipboardCheck, ClipboardList, CloudUpload, Database, FileCheck2,
  GraduationCap, History, House, LayoutDashboard, LogOut, Menu, MessageSquareText, Moon, PanelLeftClose,
  PanelLeftOpen, Settings2, ShieldCheck, Sun, Users, X, ChartNoAxesCombined,
} from 'lucide-react';
import type { LucideIcon } from 'lucide-react';
import { Brand } from '../components/brand';
import { ErrorBox, IconButton } from '../components/ui';
import { useSession, signOut } from '../features/authentication/session';
import { useData, useRpcAction } from '../lib/api';
import type { Notification } from '../lib/domain';

type Item = { to: string; label: string; icon: LucideIcon };
const teacher: { title: string; items: Item[] }[] = [
  { title: 'QUẢN LÝ', items: [
    { to: 'dashboard', label: 'Tổng quan', icon: LayoutDashboard },
    { to: 'classes', label: 'Quản lý lớp', icon: GraduationCap },
    { to: 'students', label: 'Quản lý học sinh', icon: Users },
  ] },
  { title: 'NỘI DUNG & ĐÁNH GIÁ', items: [
    { to: 'imports', label: 'Kho đề tải lên', icon: CloudUpload },
    { to: 'question-bank', label: 'Ngân hàng câu hỏi', icon: Database },
    { to: 'practice', label: 'Bài tập tự luyện', icon: BookOpenCheck },
    { to: 'exam', label: 'Bài kiểm tra', icon: ClipboardList },
    { to: 'assignment', label: 'Giao bài tập', icon: FileCheck2 },
    { to: 'grading', label: 'Chấm bài', icon: ClipboardCheck },
    { to: 'reports', label: 'Thống kê và báo cáo', icon: ChartNoAxesCombined },
  ] },
  { title: 'HỆ THỐNG', items: [
    { to: 'notifications', label: 'Thông báo', icon: Bell },
    { to: 'settings', label: 'Cài đặt', icon: Settings2 },
  ] },
];
const student: typeof teacher = [
  { title: 'HỌC TẬP', items: [
    { to: 'dashboard', label: 'Trang chủ', icon: LayoutDashboard },
    { to: 'practice', label: 'Bài tập tự luyện', icon: BookOpenCheck },
    { to: 'assignment', label: 'Bài tập được giao', icon: FileCheck2 },
    { to: 'exam', label: 'Bài kiểm tra', icon: ClipboardList },
    { to: 'history', label: 'Lịch sử làm bài', icon: History },
    { to: 'results', label: 'Kết quả học tập', icon: ChartNoAxesCombined },
  ] },
  { title: 'TÀI KHOẢN', items: [
    { to: 'support', label: 'Hỏi giáo viên', icon: MessageSquareText },
    { to: 'notifications', label: 'Thông báo', icon: Bell },
    { to: 'settings', label: 'Tài khoản', icon: Settings2 },
  ] },
];
const admin: typeof teacher = [{ title: 'QUẢN TRỊ', items: [{ to: '', label: 'Tài khoản giáo viên', icon: ShieldCheck }] }];

function stored(key: string) {
  try { return localStorage.getItem(key); } catch { return null; }
}
function preference(key: string, value: string) {
  try { localStorage.setItem(key, value); } catch { /* Storage is optional for appearance. */ }
}

export default function Workspace({ role }: { role: 'teacher' | 'student' | 'admin' }) {
  const { account, configured } = useSession();
  const location = useLocation();
  const [collapsed, setCollapsed] = useState(() => stored('mint-sidebar') === 'small');
  const [dark, setDark] = useState(() => stored('mint-theme') === 'dark' || (!stored('mint-theme') && window.matchMedia('(prefers-color-scheme: dark)').matches));
  const [mobile, setMobile] = useState(false);
  const [userMenu, setUserMenu] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const notices = useData<Notification[]>(['notifications'], 'mint_notifications', {}, Boolean(account) && role !== 'admin', 60_000);
  const readAnnouncement = useRpcAction('mint_read_notification', [['notifications']]);
  const announcement = role === 'student' ? notices.data?.find((notice) => notice.is_class_announcement && !notice.read_at) : undefined;
  const unread = notices.data?.filter((notice) => !notice.read_at).length ?? 0;

  useEffect(() => { document.documentElement.dataset.theme = dark ? 'dark' : 'light'; preference('mint-theme', dark ? 'dark' : 'light'); }, [dark]);
  useEffect(() => { preference('mint-sidebar', collapsed ? 'small' : 'full'); }, [collapsed]);
  useEffect(() => { window.scrollTo(0, 0); }, [location.pathname]);
  const groups = role === 'teacher' ? teacher : role === 'student' ? student : admin;
  const parts = location.pathname.split('/').filter(Boolean);
  const page = groups.flatMap((group) => group.items).find((item) => item.to === (parts[1] ?? ''));
  const roleLabel = role === 'teacher' ? 'Giáo viên' : role === 'student' ? 'Học sinh' : 'Quản trị viên';
  const roleDescription = !configured ? 'Xem trước cục bộ' : account?.class_name ? 'Lớp ' + account.class_name : roleLabel;
  const userName = account?.full_name || roleLabel;
  const initials = userName.split(/\s+/).slice(-2).map((part) => part[0]).join('').toUpperCase();

  return <div className={'workspace' + (collapsed ? ' is-collapsed' : '')}>
    <a className="skip-link" href="#workspace-main" onClick={(event) => { event.preventDefault(); document.getElementById('workspace-main')?.focus(); }}>Đến nội dung chính</a>
    {mobile && <button className="nav-overlay" onClick={() => setMobile(false)} aria-label="Đóng điều hướng" />}
    <aside className={'sidebar' + (mobile ? ' is-open' : '')} aria-label="Điều hướng">
      <div className="sidebar-brand"><Link to={'/' + role} onClick={() => setMobile(false)} aria-label="MinT Learning"><Brand compact={collapsed && !mobile} /></Link>
        <IconButton className="mobile-close icon-button" label="Đóng điều hướng" onClick={() => setMobile(false)}><X size={20} /></IconButton></div>
      <div className="sidebar-context"><span className="context-icon">{role === 'admin' ? <ShieldCheck size={17} /> : <GraduationCap size={18} />}</span>
        <span><b>{roleLabel}</b><small>{!configured ? 'Xem trước cục bộ' : 'Không gian làm việc'}</small></span></div>
      <nav className="sidebar-nav">
        {groups.map((group) => <div className="nav-group" key={group.title}>
          <p>{group.title}</p>
          {group.items.map(({ to, label, icon: Icon }) => <NavLink key={to} to={'/' + role + (to ? '/' + to : '')} title={label}
            aria-label={label} onClick={() => setMobile(false)} className={({ isActive }) => 'nav-item' + (isActive ? ' active' : '')}>
            <Icon size={18} strokeWidth={1.8} /><span>{label}</span>
            {to === 'notifications' && unread > 0 && <i>{Math.min(unread, 99)}</i>}
          </NavLink>)}
        </div>)}
      </nav>
      <div className="sidebar-bottom">
        <span className="sidebar-small-status"><i />{configured ? 'Đã kết nối Supabase' : 'Xem trước tệp trên thiết bị'}</span>
        <button className="collapse-button" type="button" title={collapsed ? 'Mở thanh bên' : 'Thu gọn thanh bên'} aria-label={collapsed ? 'Mở thanh bên' : 'Thu gọn thanh bên'}
          onClick={() => setCollapsed(!collapsed)}>{collapsed ? <PanelLeftOpen size={18} /> : <PanelLeftClose size={18} />}<span>Thu gọn thanh bên</span></button>
      </div>
    </aside>
    <div className="workspace-content">
      <header className="topbar"><div className="topbar-left">
        <IconButton className="icon-button mobile-menu" label="Mở điều hướng" onClick={() => setMobile(true)}><Menu size={23} /></IconButton>
        <nav className="breadcrumbs" aria-label="Vị trí"><Link to={'/' + role} aria-label="Trang đầu"><House size={17} strokeWidth={1.8} /></Link>
          <ChevronRight size={13} /><span className="breadcrumb-root">{roleLabel}</span><ChevronRight size={13} />
          <span aria-current="page">{page?.label ?? (parts[1] === 'attempt' ? 'Làm bài' : 'Tổng quan')}</span></nav>
      </div><div className="topbar-actions">
        <IconButton label={dark ? 'Bật chế độ sáng' : 'Bật chế độ tối'} onClick={() => setDark(!dark)}>{dark ? <Sun size={20} /> : <Moon size={19} />}</IconButton>
        {role !== 'admin' && <Link className="icon-button header-bell" title="Thông báo" aria-label={unread ? 'Thông báo, ' + unread + ' chưa đọc' : 'Thông báo'}
          to={'/' + role + '/notifications'}><Bell size={19} />{Boolean(unread) && <i />}</Link>}
        <span className="top-divider" />
        <div className="profile-control">
          <button className="profile-button" type="button" aria-expanded={userMenu} onClick={() => { setError(null); setUserMenu(!userMenu); }}
            onKeyDown={(event) => { if (event.key === 'Escape') setUserMenu(false); }}>
            <span className="avatar">{initials}</span><span className="profile-copy"><strong>{userName}</strong><small>{roleDescription}</small></span><ChevronDown size={14} />
          </button>
          {userMenu && <div className="profile-menu">
            {account ? <><span>{account.email}</span><button onClick={() => { void signOut().catch(setError); }}><LogOut size={17} />Đăng xuất</button></>
              : <Link to="/login">Đăng nhập</Link>}
            <Link to="/privacy">Quyền riêng tư</Link><ErrorBox error={error} />
          </div>}
        </div>
      </div></header>
      <main className="workspace-main" id="workspace-main" tabIndex={-1}>
        {announcement && <section className="class-announcement" aria-label="Thông báo lớp">
          <Bell size={22} aria-hidden="true" />
          <div role="status"><small>Thông báo lớp</small><h2>{announcement.title}</h2><p>{announcement.body}</p>
            <ErrorBox error={readAnnouncement.error} /></div>
          <IconButton label="Đóng thông báo lớp và đánh dấu đã đọc" disabled={readAnnouncement.isPending}
            onClick={() => readAnnouncement.mutate({ p_id: announcement.id })}><X size={20} /></IconButton>
        </section>}
        <Outlet />
      </main>
    </div>
  </div>;
}
