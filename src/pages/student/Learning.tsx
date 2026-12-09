import { useState } from 'react';
import { BookOpenCheck, CalendarDays, ChartNoAxesCombined, ClipboardCheck, ClipboardList, FileCheck2, History, Play, Search, Target } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { Button, ButtonLink, Dialog, Empty, ErrorBox, Field, Loading, PageHeading, Panel, Progress, Stat, Status, TextLink } from '../../components/ui';
import { useSession } from '../../features/authentication/session';
import PracticeGroupSection, { comparePracticeTitles } from '../../features/practice/PracticeGroupSection';
import { useData, useRpcAction } from '../../lib/api';
import { activities, countFormat, date, difficulties, questionKinds, subjects } from '../../lib/domain';
import type { ActivityKind, HistoryEntry, StudentActivity } from '../../lib/domain';

const icons = { practice: BookOpenCheck, exam: ClipboardList, assignment: FileCheck2 };
const summaries = {
  practice: 'Chọn bộ câu hỏi giáo viên đã công bố và luyện tập theo nhịp của bạn.',
  exam: 'Xem lịch kiểm tra và vào làm trong khung giờ của lớp.',
  assignment: 'Theo dõi bài được giao, hạn nộp và các bài đã hoàn thành.',
};
const cardEmpty = { practice: 'Chưa có bộ bài tự luyện', exam: 'Chưa có bài kiểm tra', assignment: 'Chưa có bài tập được giao' };
const hasSubmitted = (item: StudentActivity) => (item.submitted_count ?? 0) > 0;
const submissionOrder = (a: StudentActivity, b: StudentActivity) => Number(hasSubmitted(a)) - Number(hasSubmitted(b));

function useHistory() {
  return useData<HistoryEntry[]>(['history'], 'mint_attempt_history', {}, true, { refetchInterval: 30_000, refetchOnMount: 'always' });
}

export function StudentDashboard() {
  const { account } = useSession();
  const assigned = useData<StudentActivity[]>(['activities', 'student'], 'mint_activities');
  const history = useHistory();
  const rows = assigned.data ?? [];
  const done = history.data?.filter((attempt) => attempt.result && attempt.result.pending === 0) ?? [];
  const exercises = rows.filter((item) => item.kind === 'assignment');
  const assignedCompleted = exercises.filter((item) => history.data?.some((entry) => entry.activity_id === item.id && entry.result?.completed)).length;
  const exercisesLeft = exercises.length - assignedCompleted;
  const average = done.length ? done.reduce((sum, item) => sum + item.result!.score / item.result!.max_score * 10, 0) / done.length : null;
  const totalQ = done.reduce((sum, item) => sum + item.result!.correct + item.result!.incorrect, 0);
  const correct = done.reduce((sum, item) => sum + item.result!.correct, 0);
  const nextExams = rows.filter((item) => item.kind === 'exam' && +new Date(item.opens_at) > Date.now()).sort((a, b) => a.opens_at.localeCompare(b.opens_at));
  return <div className="page">
    <PageHeading title={'Chào ' + (account?.full_name || 'bạn')}>{account?.class_name ? 'Lớp ' + account.class_name + ' · Khối ' + account.grade : 'Không gian học tập của bạn'}</PageHeading>
    <ErrorBox error={assigned.error ?? history.error} retry={() => { void assigned.refetch(); void history.refetch(); }} />
    <div className="stats-grid dashboard-stats">
      <Stat label="Bài giao chưa hoàn thành" value={assigned.isSuccess && history.isSuccess ? exercisesLeft : '—'} icon={ClipboardCheck} />
      <Stat label="Điểm trung bình" value={average === null ? '—' : countFormat.format(average) + '/10'} icon={Target} tone="blue" />
      <Stat label="Câu đã làm" value={done.length ? totalQ : '—'} icon={BookOpenCheck} tone="amber" />
      <Stat label="Tỷ lệ trả lời đúng" value={totalQ ? countFormat.format(correct * 100 / totalQ) + '%' : '—'} icon={ChartNoAxesCombined} tone="violet" />
    </div>
    {exercises.length > 0 && <Panel title="Tiến độ bài tập" icon={ClipboardCheck} action={<TextLink to="/student/assignment">Xem bài được giao</TextLink>}>
      <div className="stack"><strong>{assignedCompleted}/{exercises.length} bài hoàn thành</strong>
        <Progress value={100 * assignedCompleted / exercises.length} label="Tiến độ hoàn thành bài tập" /></div>
    </Panel>}
    <div className="cards-grid">
      <Panel title="Bài mới" icon={BookOpenCheck}>
        {assigned.isPending ? <Loading /> : rows.length === 0 ? <Empty title="Chưa có bài cho lớp" icon={BookOpenCheck}>Bài sẽ xuất hiện sau khi giáo viên công bố.</Empty> :
          [...rows].sort(submissionOrder).slice(0, 5).map((item) => <div className="list-row" key={item.id}><div><strong>{item.title}</strong><small>{activities[item.kind]}</small></div>
            <TextLink to={'/student/' + item.kind}>Xem bài</TextLink></div>)}
      </Panel>
      <Panel title="Kiểm tra sắp diễn ra" icon={CalendarDays}>
        {!nextExams.length ? <Empty title="Chưa có lịch kiểm tra" icon={CalendarDays} /> : nextExams.slice(0, 5).map((item) =>
          <div className="list-row" key={item.id}><div><strong>{item.title}</strong><small>{date(item.opens_at)}</small></div><TextLink to="/student/exam">Xem lịch</TextLink></div>)}
      </Panel>
    </div>
    <Panel title="Lượt làm gần đây" icon={History} action={<TextLink to="/student/history">Xem lịch sử</TextLink>}>
      {history.isPending ? <Loading /> : !history.data?.length ? <Empty title="Chưa có lượt làm bài" icon={History} /> :
        history.data.slice(0, 4).map((item) => <HistoryRow key={item.id} item={item} />)}
    </Panel>
  </div>;
}

export function StudentActivities({ kind }: { kind: ActivityKind }) {
  const data = useData<StudentActivity[]>(['activities', 'student', kind], 'mint_activities', { p_kind: kind }, true, 30_000);
  const history = useHistory();
  const start = useRpcAction<string>('mint_start_attempt', [['history']]);
  const [current, setCurrent] = useState<StudentActivity | null>(null);
  const nav = useNavigate();
  const Icon = icons[kind];
  const list = data.data ?? [];
  const groups = new Map<string, { title: string; items: StudentActivity[] }>();
  for (const item of list) {
    if (kind !== 'practice' || !item.practice_group_id || !item.practice_group_title) continue;
    const group = groups.get(item.practice_group_id) ?? { title: item.practice_group_title, items: [] };
    group.items.push(item);
    groups.set(item.practice_group_id, group);
  }
  const blocks = [
    ...[...groups].sort(([, a], [, b]) => comparePracticeTitles(a, b)).map(([id, group]) => {
      const submitted = group.items.filter(hasSubmitted).length;
      const items = [...group.items].sort((a, b) => submissionOrder(a, b) || comparePracticeTitles(a, b));
      return { done: submitted === items.length, content: <PracticeGroupSection key={id} title={group.title} count={items.length} submitted={submitted}>
        <div className="cards-grid">{items.map(activityCard)}</div>
      </PracticeGroupSection> };
    }),
    ...list.filter((item) => !item.practice_group_id || !groups.has(item.practice_group_id))
      .map((item) => ({ done: hasSubmitted(item), content: activityCard(item) })),
  ].sort((a, b) => Number(a.done) - Number(b.done));
  function startActivity(item: StudentActivity, filters: Record<string, unknown> = {}) {
    start.mutate({ p_id: item.id, ...filters }, { onSuccess: (id) => nav('/student/attempt/' + id) });
  }
  function activityCard(item: StudentActivity) {
    const historyEntries = history.data?.filter((entry) => entry.activity_id === item.id) ?? [];
    const inProgress = historyEntries.find((entry) => entry.status === 'working');
    const latest = historyEntries.find((entry) => entry.status === 'submitted');
    const latestScored = historyEntries.find((entry) => entry.result?.pending === 0);
    const notOpen = +new Date(item.opens_at) > Date.now();
    const closed = item.closes_at !== null && +new Date(item.closes_at) <= Date.now() && !item.allow_late;
    const attemptsUsed = item.submitted_count === undefined ? historyEntries.length : item.submitted_count + Number(Boolean(inProgress));
    const submitted = hasSubmitted(item);
    const limited = Boolean(item.attempt_limit && attemptsUsed >= item.attempt_limit);
    const configurable = item.kind === 'practice' && item.mode === 'random' && !item.has_recipe && !item.item_count;
    return <Panel className="student-activity" key={item.id} icon={Icon} title={item.title}
      action={<Status tone={inProgress ? 'info' : submitted ? 'success' : notOpen ? 'info' : 'neutral'}>
        {inProgress ? 'Đang làm' : submitted ? 'Đã nộp' : notOpen ? 'Sắp mở' : closed ? 'Đã đóng' : 'Đang mở'}
      </Status>}>
      {item.description && <p>{item.description}</p>}
      <dl className="details-grid">
        <div><dt>Mở bài</dt><dd>{date(item.opens_at)}</dd></div>
        {item.closes_at && <div><dt>{kind === 'assignment' ? 'Hạn nộp' : 'Đóng bài'}</dt><dd>{date(item.closes_at)}</dd></div>}
        <div><dt>Thời lượng</dt><dd>{item.duration_minutes ? item.duration_minutes + ' phút' : 'Theo lịch mở bài'}</dd></div>
        <div><dt>Lượt đã dùng</dt><dd>{attemptsUsed}{item.attempt_limit > 0 ? '/' + item.attempt_limit : ''}</dd></div>
      </dl>
      {latestScored?.result && <p className="activity-score">Điểm gần nhất {countFormat.format(latestScored.result.score)}/{countFormat.format(latestScored.result.max_score)}</p>}
      <div className="row-actions">
        {inProgress && <ButtonLink to={'/student/attempt/' + inProgress.id}><Play size={16} />Tiếp tục làm</ButtonLink>}
        {!inProgress && !notOpen && !closed && !limited && <Button disabled={start.isPending} onClick={() => {
          start.reset(); if (configurable) setCurrent(item); else startActivity(item);
        }}><Play size={16} />{latest ? 'Làm lượt mới' : 'Bắt đầu làm'}</Button>}
        {latest && <TextLink to={'/student/attempt/' + latest.id}>{latest.result ? 'Xem kết quả' : 'Xem lượt đã nộp'}</TextLink>}
        {latestScored && latestScored.id !== latest?.id && <TextLink to={'/student/attempt/' + latestScored.id}>Xem điểm gần nhất</TextLink>}
      </div>
    </Panel>;
  }
  return <div className="page">
    <PageHeading title={activities[kind]}>{summaries[kind]}</PageHeading>
    <ErrorBox error={data.error ?? history.error ?? (!current ? start.error : null)} retry={data.error ? () => void data.refetch() : undefined} />
    {data.isPending && <Loading />}
    {data.isSuccess && !list.length && <Panel><Empty icon={Icon} title={cardEmpty[kind]}>Quay lại khi giáo viên công bố bài cho lớp.</Empty></Panel>}
    {blocks.length > 0 && <div className="cards-grid student-activity-list">{blocks.map(({ content }) => content)}</div>}
    {current && <PracticeOptions item={current} close={() => { if (!start.isPending) setCurrent(null); }}
      pending={start.isPending} error={start.error} onStart={(values) => startActivity(current, values)} />}
  </div>;
}

function PracticeOptions({ item, close, onStart, pending, error }: {
  item: StudentActivity; close: () => void; onStart: (values: Record<string, unknown>) => void; pending: boolean; error: unknown;
}) {
  const [kind, setKind] = useState('');
  const [difficulty, setDifficulty] = useState('');
  const [topic, setTopic] = useState('');
  const [byType, setByType] = useState(false);
  const [mix, setMix] = useState<Record<string, number>>({});
  const sum = Object.values(mix).reduce((total, value) => total + value, 0);
  const available = item.types.filter((entry) => (!kind || entry.kind === kind) && (!difficulty || entry.difficulty === difficulty))
    .reduce((sum, entry) => sum + entry.available, 0);
  return <Dialog title={'Luyện tập · ' + item.title} close={close}>
    <form className="stack" onSubmit={(event) => {
      event.preventDefault();
      const value = new FormData(event.currentTarget).get('count');
      onStart({ p_count: byType ? sum : Number(value), p_kind: byType ? null : kind || null, p_difficulty: difficulty || null,
        p_topic: topic || null, p_mix: byType ? Object.fromEntries(Object.entries(mix).filter(([, count]) => count > 0)) : null });
    }}>
      <Field label="Chủ đề"><select value={topic} onChange={(event) => setTopic(event.target.value)}><option value="">Tất cả chủ đề</option>
        {item.topics.map((name) => <option key={name}>{name}</option>)}</select></Field>
      <Field label="Độ khó"><select value={difficulty} onChange={(event) => setDifficulty(event.target.value)}><option value="">Tất cả độ khó</option>
        {Array.from(new Set(item.types.map((type) => type.difficulty))).map((type) => <option key={type} value={type}>{difficulties[type]}</option>)}</select></Field>
      <label className="check-option"><input type="checkbox" checked={byType} onChange={(event) => setByType(event.target.checked)} />Chọn số câu cho từng dạng</label>
      {byType ? <fieldset className="fieldset">
        <legend>Cấu trúc lượt luyện tập</legend><div className="form-grid two">
          {Array.from(new Set(item.types.map((type) => type.kind))).map((type) => <Field key={type} label={questionKinds[type]}>
            <input type="number" min={0} max={item.max_items} step={1} value={mix[type] ?? ''} onChange={(event) => setMix({ ...mix, [type]: Number(event.target.value) })} />
          </Field>)}
        </div><small>Đã chọn {sum} câu. Giới hạn {item.min_items}–{item.max_items} câu mỗi lượt.</small>
      </fieldset> : <>
        <Field label="Dạng câu"><select value={kind} onChange={(event) => setKind(event.target.value)}><option value="">Tất cả dạng được phép</option>
          {Array.from(new Set(item.types.map((type) => type.kind))).map((type) => <option key={type} value={type}>{questionKinds[type]}</option>)}</select></Field>
        <Field label="Số câu" hint={item.min_items + '–' + item.max_items + ' câu mỗi lượt. ' + (!topic ? available + ' câu khớp dạng và độ khó.' : 'Số câu theo chủ đề được kiểm tra khi bắt đầu.')}>
          <input name="count" type="number" min={item.min_items} max={item.max_items} defaultValue={Math.max(item.min_items, Math.min(10, available, item.max_items))} required /></Field>
      </>}
      <ErrorBox error={error} /><div className="form-actions"><Button variant="secondary" onClick={close} disabled={pending}>Quay lại</Button>
        <Button type="submit" disabled={pending || (byType ? sum < item.min_items || sum > item.max_items : available < item.min_items)}>
          <Play size={16} />{pending ? 'Đang tạo đề…' : 'Bắt đầu luyện tập'}</Button></div>
    </form>
  </Dialog>;
}

function HistoryRow({ item }: { item: HistoryEntry }) {
  return <div className="list-row history-row">
    <div><strong>{item.title}</strong><small>{activities[item.kind]} · {date(item.submitted_at ?? item.started_at)}
      {item.late ? ' · Nộp muộn' : ''}{item.submitted_at ? ' · ' + Math.max(0, Math.round((+new Date(item.submitted_at) - +new Date(item.started_at)) / 60000)) + ' phút' : ''}</small></div>
    {item.result ? <Status tone={item.result.pending ? 'warning' : 'success'}>
      {countFormat.format(item.result.score) + '/' + countFormat.format(item.result.max_score)}{item.result.pending ? ' · Chờ chấm' : ''}
    </Status> : <Status tone="info">{item.status === 'working' ? 'Đang làm' : item.awaiting_grade ? 'Chờ chấm tự luận' : 'Chờ công bố điểm'}</Status>}
    <TextLink to={'/student/attempt/' + item.id}>{item.status === 'working' ? 'Tiếp tục' : 'Xem lại'}</TextLink>
  </div>;
}
export function StudentHistory({ resultsOnly = false }: { resultsOnly?: boolean }) {
  const data = useHistory();
  const [kind, setKind] = useState('');
  const [subject, setSubject] = useState('');
  const [topic, setTopic] = useState('');
  const [from, setFrom] = useState('');
  const [until, setUntil] = useState('');
  const [min, setMin] = useState('');
  const [max, setMax] = useState('');
  const rows = (data.data ?? []).filter((item) =>
    (!resultsOnly || item.status === 'submitted') &&
    (!kind || item.kind === kind) && (!subject || item.subjects?.some((name) => name === subject)) &&
    (!topic || item.topics?.some((name) => name.toLocaleLowerCase('vi').includes(topic.trim().toLocaleLowerCase('vi')))) &&
    (!from || +new Date(item.started_at) >= +new Date(from + 'T00:00:00+07:00')) &&
    (!until || +new Date(item.started_at) <= +new Date(until + 'T23:59:59+07:00')) &&
    (!min || Boolean(item.result && item.result.score * 10 / item.result.max_score >= Number(min))) &&
    (!max || Boolean(item.result && item.result.score * 10 / item.result.max_score <= Number(max))));
  return <div className="page"><PageHeading title={resultsOnly ? 'Kết quả học tập' : 'Lịch sử làm bài'}>
    Xem trạng thái lượt làm, điểm và nhận xét được giáo viên công bố.
  </PageHeading>
  <Panel title="Lượt làm bài" icon={History}>
    <div className="table-tools"><label className="search"><Search size={17} /><input aria-label="Chủ đề" placeholder="Tìm chủ đề…" value={topic} onChange={(event) => setTopic(event.target.value)} /></label>
      <select aria-label="Loại bài" value={kind} onChange={(event) => setKind(event.target.value)}><option value="">Tất cả loại bài</option>
        {Object.entries(activities).map(([key, name]) => <option value={key} key={key}>{name}</option>)}</select>
      <select aria-label="Môn học" value={subject} onChange={(event) => setSubject(event.target.value)}><option value="">Tất cả môn</option>
        {Object.entries(subjects).map(([key, name]) => <option value={key} key={key}>{name}</option>)}</select>
    </div>
    <div className="form-grid four compact-grid">
      <Field label="Từ ngày"><input type="date" value={from} onChange={(event) => setFrom(event.target.value)} /></Field>
      <Field label="Đến ngày"><input type="date" value={until} onChange={(event) => setUntil(event.target.value)} /></Field>
      <Field label="Điểm từ (/10)"><input type="number" min="0" max="10" step=".1" value={min} onChange={(event) => setMin(event.target.value)} /></Field>
      <Field label="Điểm đến (/10)"><input type="number" min="0" max="10" step=".1" value={max} onChange={(event) => setMax(event.target.value)} /></Field>
    </div>
    <ErrorBox error={data.error} retry={() => void data.refetch()} />{data.isPending && <Loading />}
    {data.isSuccess && !rows.length && <Empty icon={History} title="Chưa có lượt làm phù hợp" />}
    {rows.map((item) => <HistoryRow key={item.id} item={item} />)}
  </Panel></div>;
}
