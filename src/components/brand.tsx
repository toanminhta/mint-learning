import { GraduationCap } from 'lucide-react';

export function Brand({ compact = false }: { compact?: boolean }) {
  return <span className="brand"><span className="brand-mark" aria-hidden="true">
    <svg viewBox="0 0 48 48" fill="none"><path d="M12 33V16l12 10 12-10v17M24 26v9" stroke="currentColor" strokeWidth="3.6" strokeLinecap="round" strokeLinejoin="round"/>
      <path d="M24 18c.7-4 3.8-6.5 8.4-6.5-.9 3.8-3.8 6.5-8.4 6.5Z" fill="#309676"/></svg>
  </span>{!compact && <span><b>MinT</b> Learning</span>}</span>;
}
export function EducationMark() {
  return <div className="auth-illustration" aria-hidden="true"><div className="auth-orbit" /><div className="auth-orbit orbit-inner" />
    <div className="auth-tile"><GraduationCap size={87} strokeWidth={1.05} /></div></div>;
}
