import { useState } from 'react';
import { Archive, BookOpenCheck, ClipboardList, Download, FileCheck2, FolderPlus, Plus, Send, X } from 'lucide-react';
import { Link, useSearchParams } from 'react-router-dom';
import { Button, Confirm, Dialog, Empty, ErrorBox, Field, Loading, Notice, PageHeading, Panel, Status, useToast } from '../../components/ui';
import { activities, date, difficulties, examSections, grades, purposes, questionKinds } from '../../lib/domain';
import type { Activity, ActivityKind, ClassRoom, ExamRecipeRow, ExamSection, FileVersion, Grade, Kind, PracticeGroup, RecipeRow, Roster, SourceFile } from '../../lib/domain';
import { PermanentDelete, StorageCleanup } from '../../features/management/PermanentDelete';
import PracticeGroupSection, { comparePracticeTitles } from '../../features/practice/PracticeGroupSection';
import { useData, useRpcAction } from '../../lib/api';
import { exportExcel } from '../../lib/export';

export const activityIcons = { practice: BookOpenCheck, exam: ClipboardList, assignment: FileCheck2 };
type ProgressRow = { id: string; full_name: string; class_name: string; state: string; submitted_at: string | null; score: number | null; completed: boolean };
const teacherLabels = { ...activities, assignment: 'Giao bài tập' };
const descriptions = {
  practice: 'Tạo bộ câu hỏi để học sinh tự chọn và luyện tập.',
  exam: 'Thiết lập đề kiểm tra, thời lượng và lịch công bố kết quả.',
  assignment: 'Giao bài theo lớp, nhóm hoặc từng học sinh và theo dõi hạn nộp.',
};

export function TeacherActivities({ kind }: { kind: ActivityKind }) {
  const [params, setParams] = useSearchParams();
  const initialSource = params.get('source');
  const [editor, setEditor] = useState<{ existing: Activity | null; group?: PracticeGroup } | null>(null);
  const [groupEditor, setGroupEditor] = useState<PracticeGroup | 'new' | null>(null);
  const [groupToDelete, setGroupToDelete] = useState<PracticeGroup | null>(null);
  const [moving, setMoving] = useState<Activity | null>(null);
  const [confirm, setConfirm] = useState<{ item: Activity; archive: boolean } | null>(null);
  const [progress, setProgress] = useState<Activity | null>(null);
  const [releasing, setReleasing] = useState<Activity | null>(null);
  const result = useData<Activity[]>(['activities', 'teacher', kind], 'mint_activities', { p_kind: kind });
  const files = useData<SourceFile[]>(['files'], 'mint_files');
  const classes = useData<ClassRoom[]>(['classes'], 'mint_classes');
  const groups = useData<PracticeGroup[]>(['practice-groups'], 'mint_practice_groups', {}, kind === 'practice');
  const roster = useData<Roster>(['roster'], 'mint_roster', {}, kind === 'assignment');
  const publish = useRpcAction('mint_publish_activity', [['activities'], ['stats'], ['notifications']]);
  const archive = useRpcAction('mint_archive_activity', [['activities'], ['stats']]);
  const deleteGroup = useRpcAction('mint_delete_practice_group', [['practice-groups'], ['activities']]);
  const release = useRpcAction('mint_release_results', [['activities'], ['teacher-attempts']]);
  const toast = useToast();
  const Icon = activityIcons[kind];
  const sourceMatch = files.data?.find((file) => file.versions.some((version) => version.id === initialSource));
  const active = (result.data ?? []).filter((item) => item.state !== 'archived');
  const archived = (result.data ?? []).filter((item) => item.state === 'archived');
  const rooms = (classes.data ?? []).filter((item) => !item.archived_at);
  const practiceGroups = [...(groups.data ?? [])].sort((a, b) => a.grade - b.grade || comparePracticeTitles(a, b));
  const groupIds = new Set(practiceGroups.map((group) => group.id));
  const ungrouped = active.filter((item) => !item.practice_group_id || !groupIds.has(item.practice_group_id));
  const action = confirm?.archive ? archive : publish;
  function activityRow(item: Activity) {
    const opened = +new Date(item.opens_at) <= Date.now();
    const ended = item.closes_at && +new Date(item.closes_at) <= Date.now();
    const canRelease = item.state === 'published' && item.scores_at && +new Date(item.scores_at) > Date.now() &&
      (item.kind !== 'exam' || ended);
    return <div className="list-row activity-row" key={item.id}>
      <div><strong>{item.title}</strong><small>Khối {item.grade} · {item.class_ids.length} lớp · {item.sectioned ? 'Đề tổng hợp theo tệp' : item.mode === 'random' ? 'Đề ngẫu nhiên' : 'Đề cố định'}</small>
      <small>Mở {date(item.opens_at)}{item.closes_at ? ' · Hạn ' + date(item.closes_at) : ''}</small></div>
      <Status tone={item.state === 'draft' ? 'neutral' : ended ? 'neutral' : opened ? 'success' : 'info'}>
        {item.state === 'draft' ? 'Bản nháp' : ended ? item.allow_late ? 'Đang nhận bài muộn' : 'Đã kết thúc' : opened ? 'Đã công bố' : 'Đã lên lịch'}</Status>
      <div className="row-actions">
        {item.state === 'draft' && <><Button variant="secondary" onClick={() => setEditor({ existing: item })}>Sửa bản nháp</Button>
          <Button onClick={() => { publish.reset(); setConfirm({ item, archive: false }); }}><Send size={16} />Công bố</Button></>}
        {item.state === 'published' && <Button variant="secondary" onClick={() => {
          setEditor({ existing: { ...item, id: '', state: 'draft', title: item.title + ' (bản mới)' } });
        }}>Tạo bản sửa</Button>}
        {item.kind === 'practice' && practiceGroups.some((group) => group.grade === item.grade) &&
          <Button variant="text" onClick={() => setMoving(item)}>Xếp nhóm</Button>}
        {item.kind === 'assignment' && item.state === 'published' && <Button variant="secondary" onClick={() => setProgress(item)}>Tiến độ nộp</Button>}
        {canRelease && <Button variant="secondary" onClick={() => { release.reset(); setReleasing(item); }}>Công bố điểm</Button>}
        {item.state === 'published' && <Link className="button button-text" to={'/teacher/grading?activity=' + item.id}>Xem bài nộp</Link>}
        <PermanentDelete kind="activity" id={item.id} label={item.title} />
        <Button variant="text" onClick={() => { archive.reset(); setConfirm({ item, archive: true }); }} aria-label={'Lưu trữ ' + item.title}><Archive size={17} /></Button>
      </div>
    </div>;
  }
  return <div className="page">
    <PageHeading title={teacherLabels[kind]} action={<div className="row-actions">
      {kind === 'practice' && <Button variant="secondary" onClick={() => setGroupEditor('new')}><FolderPlus size={18} />Tạo nhóm bài</Button>}
      <Button onClick={() => setEditor({ existing: null })}><Plus size={18} />{kind === 'assignment' ? 'Tạo bài giao' : 'Tạo bài mới'}</Button>
    </div>}>{descriptions[kind]}</PageHeading>
    {initialSource && <Notice>Nguồn đã chọn từ kho đề. <Button variant="text" onClick={() => setEditor({ existing: null })}>Tạo bài từ nguồn này</Button></Notice>}
    <ErrorBox error={result.error ?? files.error ?? classes.error ?? (kind === 'practice' ? groups.error : kind === 'assignment' ? roster.error : null)} retry={() => {
      void result.refetch(); void files.refetch(); void classes.refetch();
      if (kind === 'assignment') void roster.refetch();
      if (kind === 'practice') void groups.refetch();
    }} />
    {(result.isPending || (kind === 'practice' && groups.isPending)) && <Loading />}
    {kind === 'practice' && practiceGroups.length > 0 && <div className="stack">
      {practiceGroups.map((group) => {
        const children = active.filter((item) => item.practice_group_id === group.id).sort(comparePracticeTitles);
        return <PracticeGroupSection key={group.id} title={group.title} grade={group.grade} count={children.length}>
          <div className="practice-group-tools">
            <Button variant="secondary" onClick={() => setEditor({ existing: null, group })}><Plus size={16} />Thêm bài con</Button>
            <Button variant="text" onClick={() => setGroupEditor(group)}>Đổi tên nhóm</Button>
            <Button variant="text" onClick={() => { deleteGroup.reset(); setGroupToDelete(group); }}>Xóa nhóm</Button>
          </div>
          {children.length ? <div>{children.map(activityRow)}</div> : <p className="practice-empty-group">Chưa có bài trong nhóm.</p>}
        </PracticeGroupSection>;
      })}
    </div>}
    {(practiceGroups.length === 0 || ungrouped.length > 0) && <Panel
      title={kind === 'assignment' ? 'Danh sách bài giao' : practiceGroups.length ? 'Bài chưa xếp nhóm' : 'Danh sách bài'} icon={Icon}>
      {result.isSuccess && !active.length && <Empty title="Chưa có bài hiện hành" icon={Icon}
        action={<Button variant="secondary" onClick={() => setEditor({ existing: null })}><Plus size={17} />Tạo bài từ ngân hàng</Button>}>
        Chọn câu hỏi đã duyệt từ tệp nguồn để tạo bài cho lớp.
      </Empty>}
      {ungrouped.map(activityRow)}
    </Panel>}
    <StorageCleanup />
    {archived.length > 0 && <Panel title="Bài đã lưu trữ" icon={Archive}>
      {archived.map((item) => <div className="list-row" key={item.id}><strong>{item.title}</strong><Link className="button button-text" to={'/teacher/grading?activity=' + item.id}>Xem bài nộp</Link><PermanentDelete kind="activity" id={item.id} label={item.title} /></div>)}
    </Panel>}
    {editor && <ActivityEditor key={editor.existing?.id || editor.group?.id || kind} kind={kind} existing={editor.existing}
      source={sourceMatch && !editor.group ? initialSource : null} rooms={rooms} practiceGroups={practiceGroups} initialGroup={editor.group}
      files={files.data ?? []} roster={roster.data} close={() => setEditor(null)}
      saved={() => { setEditor(null); setParams({}); toast('Đã lưu bản nháp.'); }} />}
    {groupEditor && <GroupEditor group={groupEditor === 'new' ? null : groupEditor} defaultGrade={rooms[0]?.grade ?? 6}
      close={() => setGroupEditor(null)} saved={() => { setGroupEditor(null); toast('Đã lưu nhóm bài tự luyện.'); }} />}
    {groupToDelete && <Confirm title="Xóa nhóm bài tự luyện" danger confirmLabel="Xóa nhóm" onClose={() => setGroupToDelete(null)}
      pending={deleteGroup.isPending} error={deleteGroup.error} onConfirm={() => deleteGroup.mutate({ p_id: groupToDelete.id }, {
        onSuccess: () => { setGroupToDelete(null); toast('Đã xóa nhóm bài tự luyện.'); },
      })}>
      Xóa nhóm “{groupToDelete.title}”? Các bài trong nhóm sẽ chuyển về danh sách bài tự luyện, giữ nguyên lượt làm và điểm.
    </Confirm>}
    {moving && <MovePractice item={moving} groups={practiceGroups} close={() => setMoving(null)}
      saved={() => { setMoving(null); toast('Đã cập nhật nhóm bài.'); }} />}
    {confirm && <Confirm title={confirm.archive ? 'Lưu trữ bài' : 'Công bố cho lớp'} onClose={() => setConfirm(null)} error={action.error} pending={action.isPending}
      confirmLabel={confirm.archive ? 'Lưu trữ' : 'Công bố'} onConfirm={() => action.mutate({ p_id: confirm.item.id }, {
        onSuccess: () => { setConfirm(null); toast(confirm.archive ? 'Đã lưu trữ.' : 'Đã công bố cho các lớp đã chọn.'); },
      })}>
      {confirm.archive ? 'Dừng nhận lượt mới cho “' + confirm.item.title + '”. Lượt đã mở vẫn giữ nội dung và hạn nộp.'
        : 'Công bố “' + confirm.item.title + '” cho ' + confirm.item.class_ids.length + ' lớp. Học sinh có thể bắt đầu từ ' + date(confirm.item.opens_at) + '.'}
    </Confirm>}
    {progress && <AssignmentProgress item={progress} close={() => setProgress(null)} />}
    {releasing && <Confirm title="Công bố điểm ngay" onClose={() => setReleasing(null)} pending={release.isPending} error={release.error}
      confirmLabel="Công bố điểm" onConfirm={() => release.mutate({ p_activity: releasing.id }, {
        onSuccess: () => { setReleasing(null); toast('Đã công bố điểm.'); },
      })}>Công bố điểm của “{releasing.title}” theo kết quả chấm hiện tại. Đáp án vẫn theo lịch đã thiết lập.</Confirm>}
  </div>;
}

function GroupEditor({ group, defaultGrade, close, saved }: {
  group: PracticeGroup | null; defaultGrade: Grade; close: () => void; saved: () => void;
}) {
  const save = useRpcAction('mint_save_practice_group', [['practice-groups'], ['activities']]);
  return <Dialog title={group ? 'Đổi tên nhóm bài' : 'Tạo nhóm bài tự luyện'} close={() => { if (!save.isPending) close(); }}>
    <form className="stack" onSubmit={(event) => {
      event.preventDefault();
      const data = new FormData(event.currentTarget);
      save.mutate({ p_id: group?.id ?? null, p_title: data.get('title'), p_grade: group?.grade ?? Number(data.get('grade')) }, { onSuccess: saved });
    }}>
      <Field label="Tên nhóm"><input name="title" maxLength={140} required defaultValue={group?.title} /></Field>
      <Field label="Khối"><select name="grade" defaultValue={group?.grade ?? defaultGrade} disabled={Boolean(group)}>
        {grades.map((grade) => <option key={grade} value={grade}>Khối {grade}</option>)}
      </select></Field>
      <ErrorBox error={save.error} />
      <div className="form-actions">
        <Button variant="secondary" disabled={save.isPending} onClick={close}>Hủy</Button>
        <Button type="submit" disabled={save.isPending}>Lưu nhóm</Button>
      </div>
    </form>
  </Dialog>;
}

function MovePractice({ item, groups, close, saved }: {
  item: Activity; groups: PracticeGroup[]; close: () => void; saved: () => void;
}) {
  const move = useRpcAction('mint_move_practice', [['activities']]);
  return <Dialog title="Xếp nhóm bài tự luyện" close={() => { if (!move.isPending) close(); }}>
    <form className="stack" onSubmit={(event) => {
      event.preventDefault();
      const group = new FormData(event.currentTarget).get('group');
      move.mutate({ p_activity: item.id, p_group: group || null }, { onSuccess: saved });
    }}>
      <p>{item.title}</p>
      <Field label="Nhóm bài"><select name="group" defaultValue={item.practice_group_id ?? ''}>
        <option value="">Chưa xếp nhóm</option>
        {groups.filter((group) => group.grade === item.grade).map((group) => <option key={group.id} value={group.id}>{group.title}</option>)}
      </select></Field>
      <ErrorBox error={move.error} />
      <div className="form-actions">
        <Button variant="secondary" disabled={move.isPending} onClick={close}>Hủy</Button>
        <Button type="submit" disabled={move.isPending}>Lưu nhóm</Button>
      </div>
    </form>
  </Dialog>;
}

function localDate(input: string | null | undefined): string {
  if (!input) return '';
  const dp = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Ho_Chi_Minh', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  const parts = Object.fromEntries(dp.formatToParts(new Date(input)).map((part) => [part.type, part.value]));
  return [parts.year, parts.month, parts.day].join('-') + 'T' + parts.hour + ':' + parts.minute;
}
function asUtc(input: FormDataEntryValue | null): string | null {
  return input ? new Date(String(input) + ':00+07:00').toISOString() : null;
}
function numberOf(data: FormData, field: string): number | null {
  const value = data.get(field);
  return typeof value === 'string' && value !== '' ? Number(value) : null;
}
const addOrRemove = (arr: string[], value: string) => arr.includes(value) ? arr.filter((item) => item !== value) : [...arr, value];
type EditorMode = Activity['mode'] | 'exam_by_file';
type ExamSource = { id: string; label: string; filename: string; counts: FileVersion['question_counts'] };

function ActivityEditor({ kind, existing, rooms, files, roster, source, practiceGroups, initialGroup, close, saved }: {
  kind: ActivityKind; existing: Activity | null; rooms: ClassRoom[]; files: SourceFile[]; roster?: Roster;
  source: string | null; practiceGroups: PracticeGroup[]; initialGroup?: PracticeGroup; close: () => void; saved: () => void;
}) {
  const initial = files.find((record) => record.versions.some((version) => version.id === source));
  const [grade, setGrade] = useState<Grade>(existing?.grade ?? initialGroup?.grade ?? initial?.grade ?? rooms[0]?.grade ?? 6);
  const [groupId, setGroupId] = useState(existing?.practice_group_id ?? initialGroup?.id ?? '');
  const [roomIds, setRoomIds] = useState<string[]>(existing?.class_ids ?? initial?.classes.map((room) => room.id) ?? []);
  const [sourceIds, setSourceIds] = useState<string[]>(existing?.source_ids ?? (source ? [source] : []));
  const [studentIds, setStudentIds] = useState(existing?.student_ids ?? []);
  const [mode, setMode] = useState<EditorMode>(existing?.sectioned ? 'exam_by_file' : existing?.mode ?? (kind === 'practice' ? 'random' : 'fixed'));
  const [recipe, setRecipe] = useState<RecipeRow[]>(existing?.sectioned ? [] : existing?.recipe ?? []);
  const [examRecipe, setExamRecipe] = useState<ExamRecipeRow[]>(existing?.sectioned
    ? existing.recipe.filter((row): row is ExamRecipeRow => 'section' in row) : []);
  const [error, setError] = useState<unknown>(null);
  const save = useRpcAction('mint_save_activity', [['activities']]);
  const roomOptions = rooms.filter((room) => room.grade === grade);
  const sectioned = kind === 'exam' && mode === 'exam_by_file';
  const allowed: ExamSource[] = files.filter((record) => !record.archived_at && record.grade === grade
    && (sectioned || record.purpose === kind || (record.purpose === 'bank' && kind !== 'exam'))
    && roomIds.every((id) => record.classes.some((room) => room.id === id)))
    .flatMap((record) => record.versions.filter((version) => version.status === 'approved').map((version) => ({
      id: version.id, label: record.title + ' · Phiên bản ' + version.version + (sectioned ? ' · ' + purposes[record.purpose] : ''),
      filename: version.original_name, counts: version.question_counts,
    })));
  return <Dialog title={existing?.id ? 'Sửa bản nháp' : 'Tạo ' + activities[kind].toLocaleLowerCase('vi')} close={() => { if (!save.isPending) close(); }} wide>
    <form className="stack" onSubmit={(event) => {
      event.preventDefault(); setError(null); const data = new FormData(event.currentTarget);
      const selectedSources = sectioned ? [...new Set(examRecipe.map((row) => row.file_version_id))] : sourceIds;
      const validSources = selectedSources.filter((id) => allowed.some((item) => item.id === id));
      const validRooms = roomIds.filter((id) => roomOptions.some((item) => item.id === id));
      if (!validRooms.length) { setError(new Error('Chọn ít nhất một lớp.')); return; }
      if (sectioned && (!examRecipe.length || validSources.length !== selectedSources.length)) {
        setError(new Error('Thêm ít nhất một dòng và chọn tệp đã duyệt, đúng khối và phạm vi lớp cho từng dòng.')); return;
      }
      if (sectioned && examRecipe.reduce((total, row) => total + row.count, 0) > 100) {
        setError(new Error('Tổng số câu của đề tối đa là 100.')); return;
      }
      if (!validSources.length) { setError(new Error('Chọn ít nhất một nguồn đã duyệt.')); return; }
      save.mutate({ p_id: existing?.id || null, p_classes: validRooms, p_sources: validSources,
        p_students: studentIds.filter((id) => roster?.members.some((student) => student.id === id && validRooms.includes(student.class_id) && student.status === 'active')),
        p_config: {
          kind, grade, mode, title: data.get('title'), description: data.get('description'),
          ...(kind === 'practice' ? { practice_group_id: groupId || null } : {}),
          opens_at: asUtc(data.get('opens')), closes_at: asUtc(data.get('closes')), duration_minutes: numberOf(data, 'duration'),
          attempt_limit: numberOf(data, 'attempts'), max_score: numberOf(data, 'max_score'),
          item_count: sectioned || (mode === 'random' && recipe.length) ? 0 : numberOf(data, 'count'),
          min_items: numberOf(data, 'min'), max_items: numberOf(data, 'max'), completion_score: numberOf(data, 'completion'),
          recipe: sectioned ? examRecipe : mode === 'random' ? recipe : [],
          allowed_kinds: data.getAll('allowed'), shuffle_questions: data.has('shuffle_questions'),
          shuffle_options: data.has('shuffle_options'), show_questions: data.has('show_questions'), show_answers: data.has('show_answers'), show_explanations: data.has('show_explanations'),
          allow_late: data.has('late'), allow_question_support: data.has('support'), partial_credit: data.has('partial'),
          scores_at: asUtc(data.get('score_at')), answers_at: asUtc(data.get('answers_at')),
        } }, { onSuccess: saved });
    }}>
      <Field label="Tên bài"><input name="title" required maxLength={140} defaultValue={existing?.title ?? initial?.title ?? ''} /></Field>
      <Field label="Hướng dẫn (nếu có)"><textarea name="description" maxLength={1200} rows={2} defaultValue={existing?.description} /></Field>
      <div className="form-grid two">
        <Field label="Khối"><select disabled={Boolean(existing?.id)} value={grade} onChange={(event) => {
          setGrade(Number(event.target.value) as Grade); setGroupId(''); setRoomIds([]); setSourceIds([]); setStudentIds([]);
        }}>{grades.map((item) => <option key={item} value={item}>Khối {item}</option>)}</select></Field>
        <Field label="Cách tạo đề"><select value={mode} onChange={(event) => setMode(event.target.value as EditorMode)}>
          <option value="fixed">Đề cố định</option><option value="random">Đề ngẫu nhiên</option>
          {kind === 'exam' && <option value="exam_by_file">Đề tổng hợp theo tệp</option>}</select></Field>
      </div>
      {kind === 'practice' && practiceGroups.length > 0 && <Field label="Nhóm bài">
        <select value={groupId} onChange={(event) => setGroupId(event.target.value)}>
          <option value="">Chưa xếp nhóm</option>
          {practiceGroups.filter((group) => group.grade === grade).map((group) =>
            <option key={group.id} value={group.id}>{group.title}</option>)}
        </select>
      </Field>}
      <fieldset className="fieldset"><legend>Phạm vi lớp</legend><div className="check-grid">
        {roomOptions.map((room) => <label key={room.id} className="check-option"><input type="checkbox" checked={roomIds.includes(room.id)}
          onChange={() => { setRoomIds(addOrRemove(roomIds, room.id)); setStudentIds([]); }} />{room.name}</label>)}
        {!roomOptions.length && <small>Chưa có lớp. <Link to="/teacher/classes" onClick={close}>Tạo lớp</Link></small>}
      </div></fieldset>
      {kind === 'assignment' && roomIds.length > 0 && <fieldset className="fieldset"><legend>Giao riêng (tùy chọn)</legend>
        <small>Để trống để giao cho toàn bộ lớp đã chọn.</small><div className="check-grid">
          {roster?.members.filter((person) => roomIds.includes(person.class_id) && person.status === 'active').map((person) =>
            <label className="check-option" key={person.id}><input type="checkbox" checked={studentIds.includes(person.id)}
              onChange={() => setStudentIds(addOrRemove(studentIds, person.id))} />{person.full_name} ({person.class_name})</label>)}
        </div></fieldset>}
      {sectioned ? <ExamRecipeEditor rows={examRecipe} sources={allowed} preferredSource={source} change={setExamRecipe} />
        : <fieldset className="fieldset"><legend>Phiên bản tệp nguồn đã duyệt</legend><div className="check-grid">
        {allowed.map((item) => <label className="check-option" key={item.id}><input type="checkbox" checked={sourceIds.includes(item.id)}
          onChange={() => setSourceIds(addOrRemove(sourceIds, item.id))} />{item.label}</label>)}
        {!allowed.length && <small>Chưa có nguồn đúng loại, khối và phạm vi lớp. <Link to="/teacher/imports" onClick={close}>Mở kho đề</Link></small>}
      </div></fieldset>}
      <div className={'form-grid ' + (sectioned ? 'two' : 'three')}>
        {!sectioned && <Field label="Số câu cố định" hint={kind === 'practice' && mode === 'random' ? 'Để trống để học sinh tự chọn.' : 'Để trống để dùng tất cả câu đủ điều kiện.'}>
          <input disabled={mode === 'random' && recipe.length > 0} type="number" name="count" min="1" max="100" defaultValue={existing?.sectioned ? '' : existing?.item_count || ''} /></Field>}
        <Field label="Số lượt được làm" hint={kind !== 'exam' ? '0 để không giới hạn.' : undefined}>
          <input type="number" name="attempts" min={kind === 'exam' ? 1 : 0} max="100" defaultValue={existing?.attempt_limit ?? (kind === 'practice' ? 0 : 1)} required /></Field>
        <Field label="Điểm tối đa"><input type="number" name="max_score" min=".01" max="1000" step=".01" defaultValue={existing?.max_score ?? 10} required /></Field>
      </div>
      {kind === 'practice' && <div className="form-grid two">
        <Field label="Số câu tối thiểu"><input type="number" name="min" min="1" max="100" defaultValue={existing?.min_items ?? 1} /></Field>
        <Field label="Số câu tối đa"><input type="number" name="max" min="1" max="100" defaultValue={existing?.max_items ?? 100} /></Field>
      </div>}
      {kind === 'assignment' && <Field label="Điểm tối thiểu để hoàn thành" hint="Để trống nếu chỉ cần nộp bài."><input type="number" name="completion" min="0" step=".01" defaultValue={existing?.completion_score ?? ''} /></Field>}
      {!sectioned && <details className="options-disclosure"><summary>Cấu trúc câu hỏi</summary><div className="stack">
        <fieldset className="fieldset"><legend>Dạng câu được phép</legend><small>Để trống để sử dụng mọi dạng.</small><div className="check-grid">
          {Object.entries(questionKinds).map(([key, name]) => <label key={key} className="check-option"><input name="allowed" type="checkbox" value={key} defaultChecked={existing?.allowed_kinds.includes(key as Kind)} />{name}</label>)}
        </div></fieldset>
        {mode === 'random' && <>
          {recipe.map((row, index) => <div key={index} className="recipe-row">
            <Field label="Dạng"><select value={row.kind ?? ''} onChange={(event) => setRecipe(recipe.map((item, i) => i === index ? { ...item, kind: (event.target.value || undefined) as RecipeRow['kind'] } : item))}>
              <option value="">Mọi dạng</option>{Object.entries(questionKinds).map(([key, value]) => <option key={key} value={key}>{value}</option>)}</select></Field>
            <Field label="Độ khó"><select value={row.difficulty ?? ''} onChange={(event) => setRecipe(recipe.map((item, i) => i === index ? { ...item, difficulty: (event.target.value || undefined) as RecipeRow['difficulty'] } : item))}>
              <option value="">Mọi độ khó</option>{Object.entries(difficulties).map(([key, value]) => <option key={key} value={key}>{value}</option>)}</select></Field>
            <Field label="Số câu"><input type="number" min="1" max="100" value={row.count} onChange={(event) => setRecipe(recipe.map((item, i) => i === index ? { ...item, count: Number(event.target.value) } : item))} required /></Field>
            <Button variant="text" aria-label="Bỏ nhóm câu" onClick={() => setRecipe(recipe.filter((_, i) => i !== index))}><X size={18} /></Button>
          </div>)}
          <Button variant="secondary" onClick={() => setRecipe([...recipe, { kind: 'single', count: 1 }])}><Plus size={16} />Thêm nhóm theo dạng hoặc độ khó</Button>
        </>}
      </div></details>}
      <fieldset className="fieldset"><legend>Lịch làm bài và công bố (UTC+7)</legend><div className="form-grid three">
        <Field label="Mở bài"><input type="datetime-local" name="opens" defaultValue={localDate(existing?.opens_at)} /></Field>
        <Field label={kind === 'assignment' ? 'Hạn nộp' : 'Đóng bài'}><input type="datetime-local" name="closes" required={kind !== 'practice'} defaultValue={localDate(existing?.closes_at)} /></Field>
        <Field label="Thời lượng (phút)"><input type="number" name="duration" min="1" max="300" required={kind === 'exam'} defaultValue={existing?.duration_minutes ?? ''} /></Field>
        <Field label="Công bố điểm"><input type="datetime-local" name="score_at" defaultValue={localDate(existing?.scores_at)} /></Field>
        <Field label="Công bố đáp án"><input type="datetime-local" name="answers_at" defaultValue={localDate(existing?.answers_at)} /></Field>
      </div><small>Bài kiểm tra chỉ có thể công bố điểm và đáp án sau giờ đóng bài.</small></fieldset>
      <div className="check-grid">
        {([
          ['shuffle_questions', sectioned ? 'Đảo thứ tự câu trong từng phần' : 'Đảo thứ tự câu', existing?.shuffle_questions ?? mode === 'random'],
          ['shuffle_options', 'Đảo phương án trắc nghiệm', existing?.shuffle_options ?? mode === 'random'],
          ['partial', 'Tính điểm từng mệnh đề hoặc cặp ghép', existing?.partial_credit ?? true],
          ['show_questions', 'Cho xem lại câu hỏi đã làm', existing?.show_questions ?? kind !== 'exam'],
          ['show_answers', 'Cho xem lại đáp án', existing?.show_answers ?? kind === 'practice'],
          ['show_explanations', 'Cho xem lời giải', existing?.show_explanations ?? kind === 'practice'],
          ['support', 'Cho hỏi về từng câu trong lúc làm', existing?.allow_question_support ?? kind !== 'exam'],
          ...(kind === 'assignment' ? [['late', 'Nhận bài sau hạn nộp', existing?.allow_late ?? false] as const] : []),
        ] as const).map(([key, name, on]) => <label className="check-option" key={key}><input name={key} type="checkbox" defaultChecked={on} />{name}</label>)}
      </div>
      <ErrorBox error={error ?? save.error} />
      <div className="form-actions"><Button variant="secondary" onClick={close} disabled={save.isPending}>Hủy</Button>
        <Button type="submit" disabled={save.isPending}>{save.isPending ? 'Đang lưu…' : 'Lưu bản nháp'}</Button></div>
    </form>
  </Dialog>;
}

function ExamRecipeEditor({ rows, sources, preferredSource, change }: {
  rows: ExamRecipeRow[]; sources: ExamSource[]; preferredSource: string | null; change: (rows: ExamRecipeRow[]) => void;
}) {
  const sectionIds = Object.keys(examSections) as ExamSection[];
  const total = rows.reduce((sum, row) => sum + row.count, 0);
  function update(index: number, values: Partial<ExamRecipeRow>) {
    change(rows.map((row, i) => i === index ? { ...row, ...values } : row));
  }
  return <fieldset className="fieldset stack"><legend>Cấu trúc đề theo tệp</legend>
    <div className="row-actions"><strong aria-live="polite">Tổng {total}/100 câu</strong></div>
    <small>Mỗi lượt làm rút ngẫu nhiên đủ số câu ở từng dòng. Có thể thêm nhiều tệp trong một phần.</small>
    {!sources.length && <small>Chưa có tệp đã duyệt phù hợp với khối và phạm vi lớp đang chọn. Xem trạng thái duyệt và phạm vi lớp trong Kho đề tải lên.</small>}
    {sectionIds.map((sectionId) => {
      const section = examSections[sectionId];
      const count = rows.reduce((sum, row) => row.section === sectionId ? sum + row.count : sum, 0);
      const chooseKind = section.kinds.length > 1;
      return <fieldset key={sectionId} className="fieldset stack"><legend>{section.label} · {count} câu</legend>
        {rows.map((row, index) => {
          if (row.section !== sectionId) return null;
          const file = sources.find((source) => source.id === row.file_version_id);
          const counts = file?.counts;
          const available = counts ? (row.kind ? [row.kind] : section.kinds).reduce((sum, kind) => sum + (counts[kind] ?? 0), 0) : null;
          return <div key={index} className={'exam-recipe-row' + (chooseKind ? ' has-kind' : '')}>
            <Field label="Tệp đề" hint={available === null ? undefined : available < row.count
              ? 'Có ' + available + ' câu phù hợp, thiếu ' + (row.count - available) + ' câu.' : 'Có ' + available + ' câu phù hợp.'}>
              <select value={row.file_version_id} required onChange={(event) => update(index, { file_version_id: event.target.value })}>
                <option value="">Chọn tệp đề</option>
                {!file && row.file_version_id && <option value={row.file_version_id} disabled>Nguồn đã chọn không còn phù hợp</option>}
                {sources.map((source) => <option key={source.id} value={source.id}>{source.label} · {source.filename}</option>)}
              </select>
            </Field>
            {chooseKind && <Field label="Dạng câu"><select value={row.kind ?? ''} onChange={(event) => update(index, { kind: (event.target.value || undefined) as Kind | undefined })}>
              <option value="">Mọi dạng trong phần</option>
              {section.kinds.map((kind) => <option value={kind} key={kind}>{questionKinds[kind]}</option>)}
            </select></Field>}
            <Field label="Số câu"><input type="number" min="1" max="100" value={row.count || ''}
              onChange={(event) => update(index, { count: Number(event.target.value) })} required /></Field>
            <Button variant="text" aria-label={'Bỏ dòng ' + section.label} onClick={() => change(rows.filter((_, i) => i !== index))}><X size={18} /></Button>
          </div>;
        })}
        <div><Button variant="secondary" aria-label={'Thêm tệp cho ' + section.label} disabled={rows.length >= 100} onClick={() => change([...rows, {
          section: sectionId, file_version_id: sources.find((source) => source.id === preferredSource)?.id ?? (sources.length === 1 ? sources[0].id : ''),
          kind: sectionId === 'true_false' ? 'statements' : sectionId === 'written' ? 'text' : undefined, count: 1,
        }])}><Plus size={16} />Thêm tệp đề</Button></div>
      </fieldset>;
    })}
  </fieldset>;
}

function AssignmentProgress({ item, close }: { item: Activity; close: () => void }) {
  const [onlyOpen, setOnlyOpen] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const data = useData<ProgressRow[]>(['assignment-progress', item.id], 'mint_assignment_progress', { p_id: item.id });
  const rows = (data.data ?? []).filter((row) => !onlyOpen || !row.completed);
  return <Dialog title={'Tiến độ · ' + item.title} wide close={close}>
    <div className="table-tools"><label className="check-option"><input type="checkbox" checked={onlyOpen} onChange={(event) => setOnlyOpen(event.target.checked)} />Chỉ học sinh chưa hoàn thành</label>
      <Button variant="secondary" disabled={!rows.length} onClick={() => {
        void exportExcel('tien-do-giao-bai', [['Họ tên', 'Lớp', 'Trạng thái', 'Lượt nộp', 'Điểm'], ...rows.map((row) => [
          row.full_name, row.class_name, row.state, date(row.submitted_at), row.score,
        ])]).catch(setError);
      }}><Download size={17} />Xuất Excel</Button></div>
    <ErrorBox error={data.error ?? error} retry={data.error ? () => void data.refetch() : undefined} />
    {data.isPending && <Loading />}{data.isSuccess && !rows.length && <Empty title="Chưa có học sinh phù hợp" />}
    {rows.map((row) => <div className="list-row" key={row.id}><div><strong>{row.full_name}</strong><small>{row.class_name} · {date(row.submitted_at)}</small></div>
      <Status tone={row.completed ? 'success' : 'warning'}>{row.state}</Status><span>{row.score ?? '—'}</span></div>)}
  </Dialog>;
}
