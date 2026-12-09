import { useState } from 'react';
import {
  Bar, BarChart, CartesianGrid, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from 'recharts';
import {
  Activity as Wave, BarChart3, BookOpenCheck, ChartNoAxesCombined, ClipboardCheck, ClipboardList, Download,
  FileCheck2, FileText, GraduationCap, ListChecks, Users,
} from 'lucide-react';
import { Link, useSearchParams } from 'react-router-dom';
import { Button, Empty, ErrorBox, Field, Loading, PageHeading, Panel, Stat, Status, TextLink } from '../../components/ui';
import { useData } from '../../lib/api';
import { activities, countFormat, date } from '../../lib/domain';
import type { ClassRoom, HistoryEntry, Roster } from '../../lib/domain';
import { exportCsv, exportExcel } from '../../lib/export';

type Summary = Record<'classes' | 'students' | 'pending' | 'files' | 'questions' | 'exams' | 'assignments' | 'essays' |
  'submissions' | 'average' | 'highest' | 'lowest' | 'average_minutes' | 'correct_rate' | 'completion', number | null>;
type Stats = {
  summary: Summary;
  classes: { name: string; average: number | null; submissions: number }[];
  daily: { day: string; submissions: number }[];
  scores: { bucket: number; submissions: number }[];
  topics: { topic: string; appearances: number; correct: number | null }[];
  questions: { question_id: string; prompt: string; topic: string; appearances: number; answered: number; correct: number | null; blank: number; choices: Record<string, number> | null }[];
};

const statsTiles = [
  ['students', 'Học sinh đang hoạt động', Users, 'mint'], ['classes', 'Lớp đang hoạt động', GraduationCap, 'blue'],
  ['pending', 'Yêu cầu chờ duyệt', ListChecks, 'amber'], ['files', 'Tệp đã tải', FileText, 'violet'],
  ['questions', 'Câu hỏi đã duyệt', BookOpenCheck, 'mint'], ['exams', 'Kiểm tra đang diễn ra', ClipboardList, 'blue'],
  ['assignments', 'Bài tập đã giao', FileCheck2, 'amber'], ['essays', 'Câu tự luận cần chấm', ClipboardCheck, 'violet'],
] as const;
const show = (input: number | null | undefined, suffix = '') => input == null ? '—' : countFormat.format(input) + suffix;

function Chart({ title, children, present }: { title: string; children: React.ReactNode; present: boolean }) {
  return <Panel title={title} icon={BarChart3}>
    {present ? <div className="chart" role="img" aria-label={title}>{children}</div>
      : <Empty title="Chưa có dữ liệu" icon={BarChart3}>Biểu đồ sẽ cập nhật theo kết quả đã ghi nhận.</Empty>}
  </Panel>;
}
function Charts({ data }: { data: Stats }) {
  return <div className="cards-grid">
    <Chart title="Điểm trung bình theo lớp (/10)" present={data.classes.some((item) => item.average !== null)}>
      <ResponsiveContainer width="100%" height="100%"><BarChart data={data.classes}><CartesianGrid vertical={false} stroke="var(--line)" />
        <XAxis dataKey="name" tick={{ fill: 'var(--muted)' }} /><YAxis domain={[0, 10]} tick={{ fill: 'var(--muted)' }} /><Tooltip />
        <Bar dataKey="average" name="Điểm trung bình" fill="#38ad88" radius={[5, 5, 0, 0]} maxBarSize={50} />
      </BarChart></ResponsiveContainer>
    </Chart>
    <Chart title="Lượt nộp trong 30 ngày" present={data.daily.length > 0}>
      <ResponsiveContainer width="100%" height="100%"><LineChart data={data.daily}><CartesianGrid vertical={false} stroke="var(--line)" />
        <XAxis dataKey="day" tick={{ fill: 'var(--muted)' }} /><YAxis allowDecimals={false} tick={{ fill: 'var(--muted)' }} /><Tooltip />
        <Line type="monotone" dataKey="submissions" name="Lượt nộp" stroke="#5d79d6" strokeWidth={2.5} />
      </LineChart></ResponsiveContainer>
    </Chart>
    <Chart title="Phân bố điểm (/10)" present={data.scores.length > 0}>
      <ResponsiveContainer width="100%" height="100%"><BarChart data={data.scores.map((item) => ({ ...item, range: item.bucket + '–' + (item.bucket + 2) }))}>
        <CartesianGrid vertical={false} stroke="var(--line)" /><XAxis dataKey="range" tick={{ fill: 'var(--muted)' }} />
        <YAxis allowDecimals={false} tick={{ fill: 'var(--muted)' }} /><Tooltip />
        <Bar dataKey="submissions" name="Lượt nộp" fill="#7790e5" radius={[5, 5, 0, 0]} maxBarSize={50} />
      </BarChart></ResponsiveContainer>
    </Chart>
    <Chart title="Tỷ lệ đúng theo chủ đề (%)" present={data.topics.some((item) => item.correct !== null)}>
      <ResponsiveContainer width="100%" height="100%"><BarChart data={data.topics.slice(0, 12)}>
        <CartesianGrid vertical={false} stroke="var(--line)" /><XAxis dataKey="topic" tick={{ fill: 'var(--muted)' }} />
        <YAxis domain={[0, 100]} tick={{ fill: 'var(--muted)' }} /><Tooltip />
        <Bar dataKey="correct" name="Tỷ lệ đúng (%)" fill="#38ad88" radius={[5, 5, 0, 0]} maxBarSize={50} />
      </BarChart></ResponsiveContainer>
    </Chart>
  </div>;
}

export function TeacherDashboard() {
  const stats = useData<Stats>(['stats', 'dashboard'], 'mint_statistics');
  return <div className="page">
    <PageHeading title="Tổng quan giáo viên" action={<Link to="/teacher/imports" className="button button-primary"><FileText size={18} />Mở kho đề</Link>}>
      Theo dõi lớp học, nguồn câu hỏi và các lượt làm bài.
    </PageHeading>
    <ErrorBox error={stats.error} retry={() => void stats.refetch()} />{stats.isPending && <Loading />}
    {stats.data && <>
      <div className="stats-grid dashboard-stats">{statsTiles.map(([key, label, icon, tone]) => <Stat key={key} label={label} icon={icon} tone={tone} value={show(stats.data.summary[key])} />)}</div>
      <div className="stats-grid import-stats">
        <Stat label="Điểm trung bình" value={show(stats.data.summary.average, '/10')} icon={ChartNoAxesCombined} tone="blue" />
        <Stat label="Tỷ lệ hoàn thành bài giao" value={show(stats.data.summary.completion, '%')} icon={ClipboardCheck} />
        <Stat label="Lượt đã nộp" value={show(stats.data.summary.submissions)} icon={Wave} tone="violet" />
      </div>
      <Charts data={stats.data} />
      <QuestionStats data={stats.data} />
    </>}
  </div>;
}

function QuestionStats({ data }: { data: Stats }) {
  return <Panel title="Phân tích câu hỏi" icon={ListChecks}>
    {!data.questions.length && <Empty title="Chưa có câu hỏi đã làm" icon={ListChecks} />}
    {!!data.questions.length && <div className="table-wrap"><table><thead><tr><th>Câu hỏi</th><th>Lượt xuất hiện</th><th>Đã trả lời</th><th>Đúng</th><th>Bỏ trống</th><th>Lượt chọn phương án</th></tr></thead>
      <tbody>{data.questions.map((item) => <tr key={item.question_id}><td><div className="cell-prompt">{item.prompt}</div><small>{item.topic}</small></td>
        <td>{item.appearances}</td><td>{item.answered}</td><td>{show(item.correct, '%')}</td><td>{show(item.blank, '%')}</td>
        <td>{item.choices ? Object.entries(item.choices).map(([key, count]) => String.fromCharCode(65 + Number(key)) + ' ' + count).join(' · ') : '—'}</td></tr>)}</tbody></table></div>}
  </Panel>;
}
export function ReportsPage() {
  const [room, setRoom] = useState('');
  const [student, setStudent] = useState('');
  const [error, setError] = useState<unknown>(null);
  const stats = useData<Stats>(['stats', room, student], 'mint_statistics', { p_class: room || null, p_student: student || null });
  const classes = useData<ClassRoom[]>(['classes'], 'mint_classes');
  const roster = useData<Roster>(['roster'], 'mint_roster');
  const s = stats.data?.summary;
  const exportRows = () => {
    const summary: (string | number | null)[][] = [
      ['Lượt nộp', s?.submissions ?? null], ['Điểm trung bình (/10)', s?.average ?? null], ['Cao nhất (/10)', s?.highest ?? null],
      ['Thấp nhất (/10)', s?.lowest ?? null], ['Thời gian trung bình (phút)', s?.average_minutes ?? null],
      ['Tỷ lệ trả lời đúng (%)', s?.correct_rate ?? null], ['Tỷ lệ hoàn thành (%)', s?.completion ?? null],
    ];
    return [['MinT Learning', 'Kết quả học tập'], ...summary, [], ['Chủ đề', 'Lượt xuất hiện', 'Tỷ lệ đúng (%)'],
      ...(stats.data?.topics.map((item) => [item.topic, item.appearances, item.correct]) ?? []), [],
      ['Câu hỏi', 'Lượt xuất hiện', 'Đã trả lời', 'Tỷ lệ đúng (%)', 'Bỏ trống (%)'],
      ...(stats.data?.questions.map((item) => [item.prompt, item.appearances, item.answered, item.correct, item.blank]) ?? [])];
  };
  return <div className="page">
    <PageHeading title="Thống kê và báo cáo" action={<div className="row-actions"><Button variant="secondary" disabled={!s}
      onClick={() => exportCsv('bao-cao-mint', exportRows())}><Download size={17} />CSV</Button>
      <Button disabled={!s} onClick={() => { void exportExcel('bao-cao-mint', exportRows()).catch(setError); }}><Download size={17} />Excel</Button></div>}>
      Xem kết quả đã ghi nhận theo lớp, học sinh và chủ đề.
    </PageHeading>
    <Panel className="form-grid two">
      <Field label="Lớp"><select value={room} onChange={(event) => { setRoom(event.target.value); setStudent(''); }}>
        <option value="">Tất cả lớp</option>{classes.data?.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></Field>
      <Field label="Học sinh"><select value={student} onChange={(event) => setStudent(event.target.value)}>
        <option value="">Tất cả học sinh</option>{roster.data?.members.filter((item) => !room || item.class_id === room)
          .map((item) => <option value={item.id} key={item.id}>{item.full_name} · {item.class_name}</option>)}</select></Field>
    </Panel>
    <ErrorBox error={stats.error ?? classes.error ?? roster.error ?? error} />
    {stats.isPending && <Loading />}
    {stats.data && s && <>
      <div className="stats-grid dashboard-stats">
        <Stat label="Lượt đã nộp" value={show(s.submissions)} icon={FileCheck2} />
        <Stat label="Điểm trung bình" value={show(s.average, '/10')} icon={ChartNoAxesCombined} tone="blue" />
        <Stat label="Tỷ lệ đúng" value={show(s.correct_rate, '%')} icon={BookOpenCheck} tone="amber" />
        <Stat label="Hoàn thành bài giao" value={show(s.completion, '%')} icon={ClipboardCheck} tone="violet" />
      </div>
      <Panel><dl className="details-grid"><div><dt>Cao nhất</dt><dd>{show(s.highest, '/10')}</dd></div>
        <div><dt>Thấp nhất</dt><dd>{show(s.lowest, '/10')}</dd></div><div><dt>Thời gian làm trung bình</dt><dd>{show(s.average_minutes, ' phút')}</dd></div></dl></Panel>
      <Charts data={stats.data} /><QuestionStats data={stats.data} />
    </>}
  </div>;
}

export function GradingPage() {
  const [params] = useSearchParams();
  const activity = params.get('activity');
  const result = useData<HistoryEntry[]>(['teacher-attempts', activity], 'mint_teacher_attempts', { p_activity: activity });
  const [pendingOnly, setPendingOnly] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const rows = (result.data ?? []).filter((item) => !pendingOnly || (item.result?.pending ?? 0) > 0);
  return <div className="page">
    <PageHeading title="Chấm bài" action={<Button variant="secondary" disabled={!rows.length} onClick={() => {
      void exportExcel('bai-nop-mint', [['Học sinh', 'Lớp', 'Tên bài', 'Loại bài', 'Thời điểm nộp', 'Điểm', 'Thang điểm', 'Chờ chấm'],
        ...rows.map((item) => [item.student_name ?? '', item.class_name ?? '', item.title, activities[item.kind], date(item.submitted_at),
          item.result?.score ?? null, item.result?.max_score ?? null, item.result?.pending ?? null])]).catch(setError);
    }}><Download size={17} />Xuất Excel</Button>}>Mở bài nộp để chấm tự luận và gửi điểm cho học sinh.</PageHeading>
    <Panel title="Danh sách bài nộp" icon={ClipboardCheck}
      action={activity ? <TextLink to="/teacher/grading">Bỏ lọc bài</TextLink> : undefined}>
      <div className="table-tools"><label className="check-option"><input type="checkbox" checked={pendingOnly} onChange={(event) => setPendingOnly(event.target.checked)} />Chỉ bài còn câu tự luận cần chấm</label></div>
      <ErrorBox error={result.error ?? error} retry={() => void result.refetch()} />{result.isPending && <Loading />}
      {result.isSuccess && !rows.length && <Empty title="Chưa có bài nộp phù hợp" icon={ClipboardCheck} />}
      {rows.map((item) => <div className="list-row" key={item.id}>
        <div><strong>{item.title}</strong><small>{item.student_name} · {item.class_name} · {date(item.submitted_at)}</small></div>
        <Status tone={item.result?.pending ? 'warning' : 'success'}>
          {item.result?.pending ? item.result.pending + ' câu cần chấm' : item.result?.sent_at ? 'Đã gửi điểm' : 'Đã chấm'}
        </Status>
        <TextLink to={'/teacher/grading/' + item.id}>Mở bài nộp</TextLink>
      </div>)}
    </Panel>
  </div>;
}
