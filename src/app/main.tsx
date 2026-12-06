import { StrictMode, Suspense, lazy } from 'react';
import type { ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { HashRouter, Navigate, Outlet, Route, Routes, useParams } from 'react-router-dom';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import '@fontsource/be-vietnam-pro/400.css';
import '@fontsource/be-vietnam-pro/500.css';
import '@fontsource/be-vietnam-pro/600.css';
import '@fontsource/be-vietnam-pro/700.css';
import '@fontsource/be-vietnam-pro/800.css';
import '../styles/app.css';
import { ButtonLink, Empty, ErrorBox, Loading, Panel, ToastProvider } from '../components/ui';
import { SessionProvider, useSession } from '../features/authentication/session';
import { StudentSupport, SupportProvider } from '../features/support/Support';
import Workspace from '../layouts/Workspace';
import { Access, Login, Privacy, Setup, home } from '../pages/auth/Access';
import Imports, { ImportReviewPage } from '../pages/teacher/Imports';
import type { Account } from '../lib/domain';

const AdminPage = lazy(() => import('../pages/teacher/Management').then((pages) => ({ default: pages.AdminPage })));
const BankPage = lazy(() => import('../pages/teacher/Management').then((pages) => ({ default: pages.BankPage })));
const ClassesPage = lazy(() => import('../pages/teacher/Management').then((pages) => ({ default: pages.ClassesPage })));
const StudentsPage = lazy(() => import('../pages/teacher/Management').then((pages) => ({ default: pages.StudentsPage })));
const TeacherActivities = lazy(() => import('../pages/teacher/Activities').then((pages) => ({ default: pages.TeacherActivities })));
const AttemptPage = lazy(() => import('../pages/student/Attempt').then((pages) => ({ default: pages.AttemptPage })));
const StudentActivities = lazy(() => import('../pages/student/Learning').then((pages) => ({ default: pages.StudentActivities })));
const StudentDashboard = lazy(() => import('../pages/student/Learning').then((pages) => ({ default: pages.StudentDashboard })));
const StudentHistory = lazy(() => import('../pages/student/Learning').then((pages) => ({ default: pages.StudentHistory })));
const NotificationsPage = lazy(() => import('../pages/Shared').then((pages) => ({ default: pages.NotificationsPage })));
const SettingsPage = lazy(() => import('../pages/Shared').then((pages) => ({ default: pages.SettingsPage })));
const Reports = lazy(() => import('../pages/teacher/Reports').then((pages) => ({ default: pages.ReportsPage })));
const Dashboard = lazy(() => import('../pages/teacher/Reports').then((pages) => ({ default: pages.TeacherDashboard })));
const Grading = lazy(() => import('../pages/teacher/Reports').then((pages) => ({ default: pages.GradingPage })));

const cache = new QueryClient({ defaultOptions: {
  queries: { retry: 1, staleTime: 12_000, refetchOnWindowFocus: true },
  mutations: { retry: false },
} });

function Gate({ role }: { role: Account['role'] }) {
  const session = useSession();
  if (!session.ready || session.loadingProfile) return <div className="center-state"><Loading label="Đang kiểm tra phiên đăng nhập" /></div>;
  if (!session.configured) {
    if (role === 'teacher') return <Outlet />;
    return <Navigate to="/login" replace />;
  }
  if (session.failure) return <div className="center-state"><ErrorBox error={session.failure} retry={session.refresh} /></div>;
  if (!session.account) return <Navigate to="/login" replace />;
  if (session.account.status !== 'active') return <Navigate to="/access" replace />;
  if (session.account.role !== role) return <Navigate to={home(session.account.role)} replace />;
  return <Outlet />;
}
function TeacherOnly({ children }: { children: ReactNode }) {
  return useSession().configured ? children : <Setup />;
}
function Start() {
  const session = useSession();
  if (!session.ready || session.loadingProfile) return <div className="center-state"><Loading /></div>;
  if (!session.configured) return <Navigate to="/teacher/imports" replace />;
  if (session.failure) return <div className="center-state"><ErrorBox error={session.failure} retry={session.refresh} /></div>;
  if (!session.account) return <Navigate to="/login" replace />;
  if (session.account.status !== 'active') return <Navigate to="/access" replace />;
  return <Navigate to={home(session.account.role)} replace />;
}
function ReviewRoute() {
  const { version } = useParams();
  return version ? <ImportReviewPage version={version} /> : <Navigate to="/teacher/imports" replace />;
}
function AttemptRoute({ teacher = false }: { teacher?: boolean }) {
  const { id } = useParams();
  return id ? <AttemptPage id={id} teacher={teacher} /> : <Navigate to={teacher ? '/teacher/grading' : '/student/history'} replace />;
}
function NotFound() {
  return <div className="center-state"><Panel><Empty title="Không tìm thấy trang" action={<ButtonLink to="/">Về trang đầu</ButtonLink>} /></Panel></div>;
}
function Application() {
  return <Suspense fallback={<div className="center-state"><Loading /></div>}>
    <Routes>
      <Route index element={<Start />} />
      <Route path="/login" element={<Login />} />
      <Route path="/access" element={<Access />} />
      <Route path="/privacy" element={<Privacy />} />
      <Route path="/teacher" element={<Gate role="teacher" />}>
        <Route element={<Workspace role="teacher" />}>
          <Route index element={<Navigate to="imports" replace />} />
          <Route path="imports" element={<Imports />} />
          <Route path="imports/:version" element={<TeacherOnly><ReviewRoute /></TeacherOnly>} />
          <Route path="dashboard" element={<TeacherOnly><Dashboard /></TeacherOnly>} />
          <Route path="classes" element={<TeacherOnly><ClassesPage /></TeacherOnly>} />
          <Route path="students" element={<TeacherOnly><StudentsPage /></TeacherOnly>} />
          <Route path="question-bank" element={<TeacherOnly><BankPage /></TeacherOnly>} />
          <Route path="practice" element={<TeacherOnly><TeacherActivities key="practice" kind="practice" /></TeacherOnly>} />
          <Route path="exam" element={<TeacherOnly><TeacherActivities key="exam" kind="exam" /></TeacherOnly>} />
          <Route path="assignment" element={<TeacherOnly><TeacherActivities key="assignment" kind="assignment" /></TeacherOnly>} />
          <Route path="grading" element={<TeacherOnly><Grading /></TeacherOnly>} />
          <Route path="grading/:id" element={<TeacherOnly><AttemptRoute teacher /></TeacherOnly>} />
          <Route path="reports" element={<TeacherOnly><Reports /></TeacherOnly>} />
          <Route path="notifications" element={<TeacherOnly><NotificationsPage teacher /></TeacherOnly>} />
          <Route path="settings" element={<TeacherOnly><SettingsPage teacher /></TeacherOnly>} />
        </Route>
      </Route>
      <Route path="/student" element={<Gate role="student" />}>
        <Route element={<SupportProvider><Workspace role="student" /></SupportProvider>}>
          <Route index element={<Navigate to="dashboard" replace />} />
          <Route path="dashboard" element={<StudentDashboard />} />
          <Route path="practice" element={<StudentActivities key="practice" kind="practice" />} />
          <Route path="exam" element={<StudentActivities key="exam" kind="exam" />} />
          <Route path="assignment" element={<StudentActivities key="assignment" kind="assignment" />} />
          <Route path="attempt/:id" element={<AttemptRoute />} />
          <Route path="history" element={<StudentHistory key="history" />} />
          <Route path="results" element={<StudentHistory key="results" resultsOnly />} />
          <Route path="support" element={<StudentSupport />} />
          <Route path="notifications" element={<NotificationsPage teacher={false} />} />
          <Route path="settings" element={<SettingsPage teacher={false} />} />
        </Route>
      </Route>
      <Route path="/admin" element={<Gate role="super_admin" />}>
        <Route element={<Workspace role="admin" />}><Route index element={<AdminPage />} /></Route>
      </Route>
      <Route path="*" element={<NotFound />} />
    </Routes>
  </Suspense>;
}

createRoot(document.getElementById('root')!).render(
  <StrictMode><QueryClientProvider client={cache}><HashRouter><SessionProvider><ToastProvider>
    <Application />
  </ToastProvider></SessionProvider></HashRouter></QueryClientProvider></StrictMode>,
);
