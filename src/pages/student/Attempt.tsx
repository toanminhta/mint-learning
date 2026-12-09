import { useCallback, useEffect, useMemo, useState } from 'react';
import { ArrowLeft, ArrowRight, Bookmark, Check, ClipboardCheck, Clock3, CloudCheck, ImagePlus, MessageSquareText, Send, WifiOff } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { Button, Confirm, Empty, ErrorBox, Field, Loading, Notice, PageHeading, Panel, Progress, Status, TextLink, useToast } from '../../components/ui';
import { cleanImage, MathText, PrivateImage } from '../../components/question-content';
import { useSession } from '../../features/authentication/session';
import { clearAttemptDraft, useAttemptSync } from '../../features/examinations/useAttemptSync';
import { useAskTeacher } from '../../features/support/Support';
import { rpc, upload, useData, useRpcAction } from '../../lib/api';
import { activities, countFormat, date, examSections, isAnswered, questionKinds } from '../../lib/domain';
import type { Answer, Attempt, AttemptQuestion } from '../../lib/domain';

export function AttemptPage({ id, teacher = false }: { id: string; teacher?: boolean }) {
  const attempt = useData<Attempt>(['attempt', id], 'mint_attempt', { p_id: id }, true, {
    refetchOnMount: 'always',
    refetchInterval: (query) => !teacher && query.state.data?.status === 'submitted' ? 30_000 : false,
  });
  const cache = useQueryClient();
  const { account } = useSession();
  const refresh = useCallback(() => {
    void cache.invalidateQueries({ queryKey: ['attempt', id] });
    void cache.invalidateQueries({ queryKey: ['history'] });
    void cache.invalidateQueries({ queryKey: ['activities', 'student'] });
    void cache.invalidateQueries({ queryKey: ['teacher-attempts'] });
  }, [id, cache]);
  useEffect(() => {
    if (attempt.data?.status === 'submitted' && !teacher && account) clearAttemptDraft(account.id, id);
  }, [attempt.data?.status, teacher, account, id]);
  if (attempt.isPending) return <div className="page"><Loading /></div>;
  if (attempt.error) return <div className="page"><ErrorBox error={attempt.error} retry={() => void attempt.refetch()} />
    <TextLink to={teacher ? '/teacher/grading' : '/student/history'}>Về danh sách lượt làm</TextLink></div>;
  if (!attempt.data || !account) return null;
  return teacher || attempt.data.status === 'submitted'
    ? <AttemptReview key={attempt.data.id} attempt={attempt.data} />
    : <AttemptWork key={attempt.data.id} attempt={attempt.data} accountId={account.id} refresh={refresh} />;
}

function formatRemaining(s: number): string {
  const seconds = Math.max(0, s);
  return Math.floor(seconds / 60).toString().padStart(2, '0') + ':' + (seconds % 60).toString().padStart(2, '0');
}

function AttemptWork({ attempt, accountId, refresh }: { attempt: Attempt; accountId: string; refresh: () => void }) {
  const sync = useAttemptSync(attempt, accountId, refresh);
  const [index, setIndex] = useState(0);
  const [bookmarks, setBookmarks] = useState<string[]>([]);
  const [confirm, setConfirm] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const [busy, setBusy] = useState(false);
  const [uploading, setUploading] = useState(false);
  const target = attempt.questions[index];
  const ask = useAskTeacher();
  const offset = useMemo(() => +new Date(attempt.server_now) - Date.now(), [attempt.server_now]);
  const [now, setNow] = useState(Date.now);
  const seconds = attempt.deadline_at ? Math.ceil((+new Date(attempt.deadline_at) - now - offset) / 1000) : null;
  const ended = seconds !== null && seconds <= 0;
  const complete = attempt.questions.filter((question) => isAnswered(sync.visible[question.id]?.answer ?? null, sync.visible[question.id]?.asset)).length;
  const locked = sync.closed || ended || busy;
  useEffect(() => {
    if (!attempt.deadline_at) return;
    const timer = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, [attempt.deadline_at]);
  const close = sync.clear;
  useEffect(() => {
    if (!ended || sync.offline || sync.closed) return;
    let live = true;
    const submitExpired = () => {
      void rpc('mint_submit_attempt', { p_id: attempt.id }).then(() => { if (live) close(); }).catch((cause: unknown) => { if (live) setError(cause); });
    };
    submitExpired();
    const retry = window.setInterval(submitExpired, 7000);
    return () => { live = false; window.clearInterval(retry); };
  }, [attempt.id, close, ended, sync.closed, sync.offline]);

  if (!target) return <Panel><Empty title="Không tìm thấy câu hỏi trong lượt làm" /></Panel>;
  const values = sync.visible[target.id];
  const answer = values?.answer ?? null;
  const asset = values?.asset ?? null;
  const book = bookmarks.includes(target.id);
  const sections = attempt.sectioned ? Object.entries(examSections).map(([id, section]) => ({
    id, label: section.label, questions: attempt.questions.filter((question) => section.kinds.some((kind) => kind === question.kind)),
  })).filter((section) => section.questions.length) : [{ id: 'all', label: '', questions: attempt.questions }];
  const sectionLabel = sections.find((section) => section.questions.includes(target))?.label;
  const attach = (file: File) => {
    setError(null); setUploading(true);
    void cleanImage(file).then(async ({ data, extension }) => {
      const path = [attempt.id, target.id, crypto.randomUUID() + '.' + extension].join('/');
      await upload('mint-answers', path, data, data.type);
      sync.change(target.id, answer, path);
    }).catch(setError).finally(() => setUploading(false));
  };
  async function submit() {
    setBusy(true); setError(null);
    try {
      const result = await sync.flush();
      if (result === 'closed') return;
      if (result !== 'saved') throw new Error('Hãy đồng bộ các câu trả lời trước khi nộp bài.');
      await rpc('mint_submit_attempt', { p_id: attempt.id });
      sync.clear();
    } catch (cause) { setError(cause); }
    finally { setBusy(false); }
  }

  return <div className="page attempt-page">
    <TextLink to={'/student/' + attempt.kind}>Về {activities[attempt.kind].toLocaleLowerCase('vi')}</TextLink>
    <PageHeading title={attempt.title} action={seconds !== null && <div role="timer" className={'attempt-timer' + (seconds <= 120 ? ' urgent' : '')}><Clock3 size={20} />{formatRemaining(seconds)}</div>}>
      {activities[attempt.kind]} · {complete}/{attempt.questions.length} câu đã trả lời
    </PageHeading>
    <Progress value={100 * complete / attempt.questions.length} label="Tiến độ làm bài" />
    <div className="syncline" aria-live="polite">{sync.offline ? <WifiOff size={16} /> : <CloudCheck size={17} />}
      {sync.closed ? 'Đang mở kết quả…' : sync.offline ? 'Mất kết nối. Thay đổi đang được giữ tạm trong tab này.' :
        sync.saving ? 'Đang lưu câu trả lời…' : Object.keys(sync.queue).length ? 'Có thay đổi đang chờ lưu.' : 'Đã đồng bộ các câu trả lời.'}</div>
    {ended && !sync.closed && <Notice>Đã hết thời gian. Hệ thống sẽ chấm các câu được lưu trước hạn.</Notice>}
    {sync.conflict && <Notice>Một câu vừa đổi ở tab khác. Bạn có thể giữ bản nhập ở tab này hoặc tải lại để dùng bản đã lưu.
      <div className="row-actions"><Button variant="secondary" onClick={() => sync.resolveConflict(true)}>Giữ bản nhập của tôi</Button>
        <Button variant="text" onClick={() => { sync.resolveConflict(false); window.location.reload(); }}>Dùng bản đã lưu</Button></div></Notice>}
    <ErrorBox error={!confirm ? error ?? sync.error : sync.error} retry={sync.error && !sync.offline ? () => void sync.flush() : undefined} />
    <div className="attempt-grid">
      <Panel title={'Câu ' + target.position} description={(sectionLabel && sectionLabel !== questionKinds[target.kind] ? sectionLabel + ' · ' : '')
        + questionKinds[target.kind] + ' · ' + countFormat.format(target.points) + ' điểm'}
        action={<Button variant="text" aria-pressed={book} onClick={() => setBookmarks((old) => book ? old.filter((value) => value !== target.id) : [...old, target.id])}>
          <Bookmark size={18} fill={book ? 'currentColor' : 'none'} />{book ? 'Đã đánh dấu' : 'Đánh dấu'}</Button>}>
        <div className="problem"><MathText value={target.prompt} /></div>
        {!!target.assets.length && <div className="media-row">{target.assets.map((path) => <PrivateImage key={path} path={path} />)}</div>}
        <AnswerInputs key={target.id} question={target} value={answer} disabled={locked || uploading} onChange={(value) => sync.change(target.id, value, asset)} />
        {target.kind === 'essay_image' && <div className="row-actions">{asset && <PrivateImage bucket="mint-answers" path={asset} alt="Ảnh bài làm" />}
          <label className="button button-secondary image-picker"><ImagePlus size={17} />
            {uploading ? 'Đang tải ảnh…' : asset ? 'Thay ảnh' : 'Đính kèm ảnh bài làm'}
            <input type="file" aria-label="Ảnh bài làm" accept="image/png,image/jpeg" disabled={locked || uploading || sync.offline} onChange={(event) => {
              const file = event.target.files?.[0]; event.target.value = ''; if (file) attach(file);
            }} /></label>{asset && <Button variant="text" disabled={locked || uploading} onClick={() => sync.change(target.id, answer, null)}>Bỏ ảnh</Button>}</div>}
        <div className="attempt-footer">
          <Button variant="secondary" disabled={index === 0 || uploading} onClick={() => setIndex(index - 1)}><ArrowLeft size={17} />Câu trước</Button>
          {attempt.can_ask && <Button variant="text" onClick={() => ask({ activity_id: attempt.activity_id, title: attempt.title,
            attempt_id: attempt.id, position: target.position, question_id: target.id })}><MessageSquareText size={18} />Hỏi giáo viên về câu này</Button>}
          {index < attempt.questions.length - 1 ? <Button disabled={uploading} onClick={() => setIndex(index + 1)}>Câu tiếp <ArrowRight size={17} /></Button> :
            <Button disabled={locked || uploading || sync.offline} onClick={() => setConfirm(true)}><Send size={16} />Nộp bài</Button>}
        </div>
      </Panel>
      <Panel title="Danh sách câu" icon={ClipboardCheck} className="question-navigation">
        <div className="stack">{sections.map((section) => <div key={section.id}>
          {section.label && <h3 className="exam-navigation-part">{section.label}</h3>}
          <div className="question-grid">{section.questions.map((question) => {
            const i = question.position - 1;
            const done = isAnswered(sync.visible[question.id]?.answer ?? null, sync.visible[question.id]?.asset);
            const marked = bookmarks.includes(question.id);
            return <button type="button" key={question.id} disabled={uploading}
              className={'question-jump' + (done ? ' is-answered' : '') + (marked ? ' is-marked' : '') + (index === i ? ' is-current' : '')}
              aria-current={index === i ? 'step' : undefined} aria-label={'Câu ' + question.position + (done ? ', đã trả lời' : ', chưa trả lời') + (marked ? ', đã đánh dấu' : '')}
              onClick={() => setIndex(i)}>{question.position}</button>;
          })}</div>
        </div>)}</div>
        <p>{attempt.questions.length - complete} câu còn bỏ trống</p>
        <Button disabled={locked || sync.offline || uploading} onClick={() => { setError(null); setConfirm(true); }}><Send size={16} />Nộp bài</Button>
      </Panel>
    </div>
    {confirm && !sync.closed && <Confirm title="Nộp bài làm" onClose={() => { setConfirm(false); setError(null); }} pending={busy}
      error={error} confirmLabel="Nộp bài" onConfirm={() => void submit()}>
      Bạn đã trả lời {complete}/{attempt.questions.length} câu. Sau khi nộp, bài sẽ được khóa để chấm.
    </Confirm>}
  </div>;
}

function AnswerInputs({ question, value, disabled, onChange }: {
  question: AttemptQuestion; value: Answer; disabled?: boolean; onChange: (answer: Answer) => void;
}) {
  const choices = question.kind === 'boolean' ? [{ id: 'true', label: 'Đúng' }, { id: 'false', label: 'Sai' }] : question.options;
  const multiple = question.kind === 'multi';
  const stringValue = typeof value === 'string' ? value : '';
  const arrayValue = Array.isArray(value) ? value : [];
  function ordered(index: number, choice: string | null) {
    const next = question.options.map((_, pos) => arrayValue[pos] ?? null);
    next[index] = choice;
    onChange(next);
  }
  if (question.kind === 'single' || question.kind === 'multi' || question.kind === 'boolean') return <fieldset disabled={disabled} className="answer-choices">
    <legend className="visually-hidden">Phương án trả lời</legend>
    {choices.map((item, index) => {
      const checked = multiple ? arrayValue.includes(item.id) : stringValue === item.id;
      return <label className={'answer-choice' + (checked ? ' selected' : '')} key={item.id}>
        <input type={multiple ? 'checkbox' : 'radio'} name={'question-' + question.id} checked={checked}
          onChange={() => onChange(multiple ? checked ? arrayValue.filter((id) => id !== item.id) : [...arrayValue, item.id] : item.id)} />
        {question.kind !== 'boolean' && <span className="choice-letter">{String.fromCharCode(65 + index)}</span>}
        <MathText value={item.label} />
      </label>;
    })}
  </fieldset>;
  if (question.kind === 'statements' || question.kind === 'match') return <fieldset disabled={disabled} className="answer-choices">
    <legend className="visually-hidden">Trả lời theo từng mục</legend>
    {question.options.map((item, index) => <div className="statement" key={item.id}>
      <MathText value={item.label} />
      {question.kind === 'statements' ? <div className="row-actions">{['true', 'false'].map((choice) => <Button variant="secondary" className={arrayValue[index] === choice ? 'selected' : ''}
        key={choice} aria-pressed={arrayValue[index] === choice} onClick={() => ordered(index, arrayValue[index] === choice ? null : choice)}>{choice === 'true' ? 'Đúng' : 'Sai'}</Button>)}</div> :
        <select aria-label={'Ghép mục ' + (index + 1)} value={arrayValue[index] ?? ''} onChange={(event) => ordered(index, event.target.value || null)}>
          <option value="">Chọn mục tương ứng</option>{question.right.map((right) => <option key={right.id} value={right.id}
            disabled={arrayValue.includes(right.id) && arrayValue[index] !== right.id}>{right.label}</option>)}</select>}
    </div>)}
  </fieldset>;
  if (question.kind === 'number') {
    const number = value && typeof value === 'object' && !Array.isArray(value) ? value : { value: '', unit: '' };
    return <fieldset className="form-grid two" disabled={disabled}>
      <legend className="visually-hidden">Trả lời bằng số</legend>
      <Field label="Giá trị"><input inputMode="decimal" maxLength={35} value={number.value} onChange={(event) => onChange({ ...number, value: event.target.value })} /></Field>
      {question.unit && <Field label="Đơn vị"><input maxLength={30} value={number.unit} onChange={(event) => onChange({ ...number, unit: event.target.value })} /></Field>}
    </fieldset>;
  }
  return <Field label="Câu trả lời">
    {question.kind.startsWith('essay') ? <textarea value={stringValue} onChange={(event) => onChange(event.target.value)} rows={7} maxLength={16000} disabled={disabled} /> :
      <input value={stringValue} onChange={(event) => onChange(event.target.value)} maxLength={1000} disabled={disabled} />}
  </Field>;
}

function showAnswer(question: AttemptQuestion, value: Answer): string {
  if (Array.isArray(value)) {
    if (question.kind === 'statements') return value.map((answer, i) => (i + 1) + '. ' + (answer === 'true' ? 'Đúng' : answer === 'false' ? 'Sai' : '—')).join(' · ');
    if (question.kind === 'match') return value.map((answer, i) => (i + 1) + ' → ' + (question.right.find((option) => option.id === answer)?.label ?? '—')).join(' · ');
    if (question.kind === 'multi') return value.map((answer) => question.options.find((option) => option.id === answer)?.label).filter(Boolean).join(' · ');
    return value.filter(Boolean).join(' · ');
  }
  if (typeof value === 'string') {
    if (question.kind === 'single') return question.options.find((option) => option.id === value)?.label ?? value;
    if (question.kind === 'boolean') return value === 'true' ? 'Đúng' : 'Sai';
    if (question.kind === 'number') return value + (question.unit ? ' ' + question.unit : '');
    return value;
  }
  return value ? [value.value, value.unit].filter(Boolean).join(' ') : '';
}
function AttemptReview({ attempt }: { attempt: Attempt }) {
  const result = attempt.result;
  const ask = useAskTeacher();
  const toast = useToast();
  const [sending, setSending] = useState(false);
  const send = useRpcAction('mint_send_attempt_score', [['attempt', attempt.id], ['teacher-attempts'], ['history'], ['notifications']]);
  const awaitingGrade = attempt.awaiting_grade || Boolean(result?.pending);
  const score = result ? countFormat.format(result.score) + '/' + countFormat.format(result.max_score) : '';
  return <div className="page">
    <TextLink to={attempt.teacher ? '/teacher/grading' : '/student/history'}>Về danh sách lượt làm</TextLink>
    <PageHeading title={attempt.title}>{attempt.teacher && attempt.student_name ? attempt.student_name + ' · ' : ''}{activities[attempt.kind]} · Nộp {date(attempt.submitted_at)}</PageHeading>
    <Panel title="Kết quả lượt làm" icon={ClipboardCheck}
      action={<Status tone={awaitingGrade ? 'warning' : result ? 'success' : 'info'}>
        {awaitingGrade ? 'Chờ chấm tự luận' : attempt.teacher && result?.sent_at ? 'Đã gửi điểm' : result ? 'Đã chấm' : 'Chờ công bố điểm'}
      </Status>}>
      {result ? <div className="result-summary"><strong>{countFormat.format(result.score)}<small>/{countFormat.format(result.max_score)}</small></strong>
        <div><span>{result.correct} đúng</span><span>{result.incorrect} chưa đúng hoàn toàn</span><span>{result.blank} bỏ trống</span>
          {result.pending > 0 && <span>{result.pending} chờ chấm</span>}</div></div> :
        <p>{awaitingGrade ? 'Giáo viên sẽ chấm câu tự luận của lượt làm này.' : 'Điểm sẽ hiển thị ở đây khi được công bố.'}</p>}
      {attempt.teacher && result?.sent_at && <div className="score-delivery"><small>Đã gửi lúc {date(result.sent_at)}</small></div>}
      {attempt.teacher && attempt.can_send_score && <div className="score-delivery">
        <Button onClick={() => { send.reset(); setSending(true); }}><Send size={16} />Gửi điểm</Button>
      </div>}
    </Panel>
    <Panel title="Bài làm đã lưu" icon={Check}>
      {attempt.questions.length === 0 && <Empty title="Phần xem lại chưa mở" icon={ClipboardCheck} />}
      {attempt.questions.map((question) => <details className="question-disclosure" key={question.id}>
        <summary><span>Câu {question.position}</span><span className="question-preview-text">{question.prompt}</span>
          {question.awarded !== null && <Status tone={question.awarded === question.points ? 'success' : 'neutral'}>
            {countFormat.format(question.awarded)}/{countFormat.format(question.points)} điểm</Status>}</summary>
        <div className="review-answer">
          <MathText value={question.prompt} />
          {question.assets.map((path) => <PrivateImage key={path} path={path} />)}
          <div><b>Câu trả lời</b><p><MathText value={showAnswer(question, question.answer) || (question.answer_asset ? 'Ảnh bài làm' : 'Bỏ trống')} /></p></div>
          {question.answer_asset && <PrivateImage bucket="mint-answers" path={question.answer_asset} alt="Ảnh bài làm" />}
          {question.expected !== null && <div><b>Đáp án</b><p><MathText value={showAnswer(question, question.expected)} /></p></div>}
          {question.explanation && <div><b>Lời giải</b><p><MathText value={question.explanation} /></p></div>}
          {question.feedback && <div><b>Nhận xét</b><p>{question.feedback}</p></div>}
          {attempt.teacher && question.kind.startsWith('essay') && isAnswered(question.answer, question.answer_asset) && <GradeEssay question={question} id={attempt.id} />}
          {!attempt.teacher && attempt.can_ask && <Button variant="text" onClick={() => ask({ activity_id: attempt.activity_id, title: attempt.title,
            attempt_id: attempt.id, position: question.position, question_id: question.id })}><MessageSquareText size={17} />Hỏi giáo viên về câu này</Button>}
        </div>
      </details>)}
    </Panel>
    {sending && <Confirm title="Gửi điểm cho học sinh" confirmLabel="Gửi điểm" onClose={() => setSending(false)}
      pending={send.isPending} error={send.error} onConfirm={() => send.mutate({ p_attempt: attempt.id }, {
        onSuccess: () => { setSending(false); toast('Đã gửi điểm cho học sinh.'); },
      })}>
      {attempt.student_name ?? 'Học sinh'} sẽ nhận thông báo điểm {score} và có thể mở lại bài để xem kết quả.
    </Confirm>}
  </div>;
}
function GradeEssay({ question, id }: { question: AttemptQuestion; id: string }) {
  const toast = useToast();
  const grade = useRpcAction('mint_grade_essay', [['attempt', id], ['teacher-attempts'], ['stats'], ['assignment-progress']]);
  return <form className="essay-form stack" onSubmit={(event) => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    grade.mutate({ p_question: question.id, p_points: Number(data.get('points')), p_feedback: data.get('feedback') },
      { onSuccess: () => toast('Đã lưu điểm và nhận xét.') });
  }}>
    {question.rubric && <div><b>Tiêu chí chấm</b><p>{question.rubric}</p></div>}
    <Field label={'Điểm trên ' + question.points}><input name="points" type="number" step=".01" min="0" max={question.points} required defaultValue={question.awarded ?? ''} /></Field>
    <Field label="Nhận xét"><textarea name="feedback" maxLength={5000} rows={3} defaultValue={question.feedback ?? ''} /></Field>
    <ErrorBox error={grade.error} /><Button type="submit" disabled={grade.isPending}>Lưu điểm</Button>
  </form>;
}
