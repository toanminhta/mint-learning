import type { ReactNode } from 'react';
import { ChevronRight, FolderOpen } from 'lucide-react';

const titleOrder = new Intl.Collator('vi', { numeric: true });
export const comparePracticeTitles = (left: { title: string }, right: { title: string }) => titleOrder.compare(left.title, right.title);

export default function PracticeGroupSection({ title, count, grade, submitted, children }: {
  title: string; count: number; grade?: number; submitted?: number; children: ReactNode;
}) {
  return <details className="practice-group" open>
    <summary>
      <ChevronRight className="practice-group-arrow" size={17} aria-hidden="true" />
      <span className="panel-icon"><FolderOpen size={19} aria-hidden="true" /></span>
      <span className="practice-group-name"><strong>{title}</strong><small>{grade && 'Khối ' + grade + ' · '}{count} bài</small></span>
      {submitted !== undefined && <span className={'practice-group-progress' + (submitted === count ? ' is-complete' : '')}>
        {submitted}/{count} bài đã nộp{submitted === count && ' · Hoàn thành'}
      </span>}
    </summary>
    <div className="practice-group-content">{children}</div>
  </details>;
}
