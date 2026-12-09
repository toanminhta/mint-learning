import { useState } from 'react';
import { Archive, ChevronDown, Copy, Database, GraduationCap, Plus, RefreshCw, Search, ShieldCheck, Users } from 'lucide-react';
import { Link, useSearchParams } from 'react-router-dom';
import { Button, Confirm, Dialog, Empty, ErrorBox, Field, Loading, PageHeading, Panel, Status, TextLink, useToast } from '../../components/ui';
import { PermanentDelete, StorageCleanup } from '../../features/management/PermanentDelete';
import { QuestionFields } from '../../features/file-import/QuestionFields';
import { useData, useRpcAction } from '../../lib/api';
import { date, grades, questionKinds, subjects } from '../../lib/domain';
import type { Account, BankQuestion, ClassRoom, Grade, Roster, SourceFile } from '../../lib/domain';

const accountLabels = { pending: 'Chờ duyệt', active: 'Đang hoạt động', locked: 'Đã khóa', inactive: 'Đã thu hồi quyền' } as const;
export function ClassesPage() {
  const data = useData<ClassRoom[]>(['classes'], 'mint_classes');
  const save = useRpcAction('mint_save_class', [['classes'], ['stats']]);
  const manage = useRpcAction('mint_manage_class', [['classes'], ['stats']]);
  const [editing, setEditing] = useState<{ id: string | null; name: string; grade: Grade } | null>(null);
  const [confirm, setConfirm] = useState<{ id: string; label: string; action: 'archive' | 'rotate' } | null>(null);
  const toast = useToast();
  return <div className="page">
    <PageHeading title="Quản lý lớp" action={<Button onClick={() => { save.reset(); setEditing({ id: null, name: '', grade: 6 }); }}><Plus size={18} />Tạo lớp</Button>}>
      Tạo lớp theo khối và chia sẻ mã tham gia cho học sinh.
    </PageHeading>
    <StorageCleanup />
    <ErrorBox error={data.error} retry={() => void data.refetch()} />
    {data.isPending && <Loading />}
    {data.data?.length === 0 && <Panel><Empty icon={GraduationCap} title="Chưa có lớp học">Tạo lớp để duyệt học sinh và công bố bài cho lớp.</Empty></Panel>}
    <div className="cards-grid">{data.data?.map((room) => <Panel key={room.id} icon={GraduationCap} title={room.name}
      description={'Khối ' + room.grade + ' · ' + room.students + ' học sinh đang hoạt động'}
      action={<Status tone={room.archived_at ? 'neutral' : 'success'}>{room.archived_at ? 'Đã lưu trữ' : 'Đang mở'}</Status>}>
      {!room.archived_at && <>
        <div className="invite"><span>Mã tham gia <strong>{room.code}</strong></span>
          <Button variant="secondary" onClick={() => { void navigator.clipboard.writeText(room.code).then(() => toast('Đã sao chép mã.')).catch(() => toast('Hãy chọn và sao chép mã hiển thị.', true)); }}><Copy size={15} />Sao chép</Button></div>
        <div className="row-actions">
          <Button variant="text" onClick={() => { save.reset(); setEditing(room); }}>Sửa tên lớp</Button>
          <Button variant="text" onClick={() => { manage.reset(); setConfirm({ id: room.id, label: room.name, action: 'rotate' }); }}><RefreshCw size={15} />Đổi mã</Button>
          <Button variant="text" onClick={() => { manage.reset(); setConfirm({ id: room.id, label: room.name, action: 'archive' }); }}><Archive size={15} />Lưu trữ</Button>
        </div>
      </>}
      <PermanentDelete kind="class" id={room.id} label={room.name} />
    </Panel>)}</div>
    {editing && <Dialog title={editing.id ? 'Sửa tên lớp' : 'Tạo lớp học'} close={() => { if (!save.isPending) setEditing(null); }}>
      <form className="stack" onSubmit={(event) => {
        event.preventDefault(); save.mutate({ p_id: editing.id, p_name: editing.name, p_grade: editing.grade },
          { onSuccess: () => { setEditing(null); toast('Đã lưu lớp học.'); } });
      }}>
        <Field label="Tên lớp"><input required maxLength={48} value={editing.name} onChange={(event) => setEditing({ ...editing, name: event.target.value })} /></Field>
        <Field label="Khối"><select disabled={Boolean(editing.id)} value={editing.grade} onChange={(event) => setEditing({ ...editing, grade: Number(event.target.value) as Grade })}>
          {grades.map((grade) => <option key={grade} value={grade}>Khối {grade}</option>)}
        </select></Field>
        <ErrorBox error={save.error} />
        <div className="form-actions"><Button variant="secondary" onClick={() => setEditing(null)} disabled={save.isPending}>Hủy</Button><Button type="submit" disabled={save.isPending}>Lưu lớp</Button></div>
      </form>
    </Dialog>}
    {confirm && <Confirm title={confirm.action === 'rotate' ? 'Đổi mã tham gia' : 'Lưu trữ lớp'} onClose={() => setConfirm(null)} pending={manage.isPending}
      error={manage.error} onConfirm={() => manage.mutate({ p_id: confirm.id, p_action: confirm.action }, { onSuccess: () => { setConfirm(null); toast('Đã cập nhật lớp.'); } })}>
      {confirm.action === 'rotate' ? 'Mã tham gia hiện tại của ' + confirm.label + ' sẽ hết hiệu lực.' : 'Lớp ' + confirm.label + ' sẽ đóng nhận học sinh và công bố bài mới.'}
    </Confirm>}
  </div>;
}

export function StudentsPage() {
  const data = useData<Roster>(['roster'], 'mint_roster');
  const rooms = useData<ClassRoom[]>(['classes'], 'mint_classes');
  const review = useRpcAction('mint_review_enrollment', [['roster'], ['classes'], ['stats']]);
  const manage = useRpcAction('mint_manage_student', [['roster'], ['classes'], ['stats']]);
  const [search, setSearch] = useState('');
  const [classId, setClassId] = useState('');
  const [move, setMove] = useState<{ id: string; class_id: string; target: string } | null>(null);
  const [confirm, setConfirm] = useState<{ id: string; name: string; action: string } | null>(null);
  const toast = useToast();
  const members = (data.data?.members ?? []).filter((person) => (!classId || person.class_id === classId)
    && (person.full_name + ' ' + person.email).toLocaleLowerCase('vi').includes(search.trim().toLocaleLowerCase('vi')));
  return <div className="page">
    <PageHeading title="Quản lý học sinh">Duyệt yêu cầu tham gia và quản lý quyền truy cập lớp.</PageHeading>
    <StorageCleanup />
    <ErrorBox error={data.error ?? rooms.error} retry={() => { void data.refetch(); void rooms.refetch(); }} />
    {data.isPending && <Loading />}
    <Panel title="Yêu cầu tham gia" icon={Users}>
      <ErrorBox error={review.error} />
      {data.data?.requests.length === 0 && <Empty title="Chưa có yêu cầu chờ duyệt" icon={Users} />}
      {data.data?.requests.map((item) => <div className="list-row" key={item.id}>
        <div><strong>{item.full_name}</strong><small>{item.email} · Lớp {item.class_name} · {date(item.created_at)}</small></div>
        <div className="row-actions">{[false, true].map((approve) => <Button key={String(approve)} variant={approve ? 'primary' : 'secondary'}
          disabled={review.isPending} onClick={() => review.mutate({ p_id: item.id, p_approve: approve },
            { onSuccess: () => toast(approve ? 'Đã duyệt học sinh.' : 'Đã từ chối yêu cầu.') })}>{approve ? 'Phê duyệt' : 'Từ chối'}</Button>)}
          <PermanentDelete kind="student" id={item.student_id} label={item.email} />
        </div>
      </div>)}
    </Panel>
    <Panel title="Danh sách học sinh" icon={GraduationCap}>
      <div className="table-tools"><label className="search"><Search size={16} />
        <input aria-label="Tìm học sinh" placeholder="Tìm tên hoặc Gmail…" value={search} onChange={(event) => setSearch(event.target.value)} /></label>
        <select aria-label="Lọc theo lớp" value={classId} onChange={(event) => setClassId(event.target.value)}><option value="">Tất cả lớp</option>
          {rooms.data?.filter((room) => !room.archived_at).map((room) => <option value={room.id} key={room.id}>{room.name}</option>)}</select>
      </div>
      {data.isSuccess && !members.length && <Empty title="Chưa có học sinh phù hợp" icon={Users} />}
      {members.map((person) => <div className="list-row" key={person.id}>
        <div><strong>{person.full_name}</strong><small>{person.email} · {person.class_name}</small></div>
        <Status tone={person.status === 'active' ? 'success' : 'warning'}>{accountLabels[person.status]}</Status>
        <div className="row-actions">
          <Button variant="text" onClick={() => { manage.reset(); setMove({ id: person.id, class_id: person.class_id, target: '' }); }}>Chuyển lớp</Button>
          <Button variant="text" onClick={() => {
            manage.reset(); setConfirm({ id: person.id, name: person.full_name, action: person.status === 'locked' ? 'unlock' : person.status === 'inactive' ? 'reactivate' : 'lock' });
          }}>{person.status === 'locked' ? 'Mở khóa' : person.status === 'inactive' ? 'Cấp lại quyền' : 'Khóa'}</Button>
          {person.status !== 'inactive' && <Button variant="text" onClick={() => { manage.reset(); setConfirm({ id: person.id, name: person.full_name, action: 'revoke' }); }}>Thu hồi quyền</Button>}
          <PermanentDelete kind="student" id={person.id} label={person.email} />
        </div>
      </div>)}
    </Panel>
    {confirm && <Confirm title="Cập nhật quyền học sinh" onClose={() => setConfirm(null)} pending={manage.isPending} error={manage.error}
      onConfirm={() => manage.mutate({ p_student: confirm.id, p_action: confirm.action }, { onSuccess: () => { setConfirm(null); toast('Đã cập nhật quyền học sinh.'); } })}>
      {({ lock: 'Khóa quyền truy cập của ', unlock: 'Mở khóa cho ', revoke: 'Thu hồi quyền truy cập của ', reactivate: 'Cấp lại quyền cho ' } as Record<string, string>)[confirm.action]}
      <strong>{confirm.name}</strong>?
    </Confirm>}
    {move && <Dialog title="Chuyển học sinh sang lớp khác" close={() => { if (!manage.isPending) setMove(null); }}>
      <Field label="Lớp mới"><select value={move.target} onChange={(event) => setMove({ ...move, target: event.target.value })}><option value="">Chọn lớp</option>
        {rooms.data?.filter((room) => !room.archived_at && room.id !== move.class_id).map((room) => <option value={room.id} key={room.id}>{room.name}</option>)}</select></Field>
      <ErrorBox error={manage.error} /><div className="form-actions"><Button variant="secondary" onClick={() => setMove(null)} disabled={manage.isPending}>Hủy</Button>
        <Button disabled={!move.target || manage.isPending} onClick={() => manage.mutate({ p_student: move.id, p_action: 'move', p_class: move.target },
          { onSuccess: () => { setMove(null); toast('Đã chuyển lớp.'); } })}>Chuyển lớp</Button></div>
    </Dialog>}
  </div>;
}

export function BankPage() {
  const [parameters, setParameters] = useSearchParams();
  const source = parameters.get('source');
  const data = useData<BankQuestion[]>(['questions', source], 'mint_questions', { p_file_version: source });
  const sources = useData<SourceFile[]>(['files'], 'mint_files');
  const [search, setSearch] = useState('');
  const [grade, setGrade] = useState('');
  const [subject, setSubject] = useState('');
  const [draft, setDraft] = useState<BankQuestion | null>(null);
  const [archive, setArchive] = useState<BankQuestion | null>(null);
  const edit = useRpcAction('mint_edit_question', [['questions']]);
  const hide = useRpcAction('mint_archive_question', [['questions'], ['files']]);
  const toast = useToast();
  const term = search.toLocaleLowerCase('vi').trim();
  const byFile = new Map<string, BankQuestion[]>();
  for (const question of data.data ?? []) {
    const questions = byFile.get(question.source_id) ?? [];
    questions.push(question);
    byFile.set(question.source_id, questions);
  }
  const matches = (value: string) => value.toLocaleLowerCase('vi').includes(term);
  const files = (sources.data ?? []).filter((file) => (!source || file.versions.some((version) => version.id === source))
    && (!grade || String(file.grade) === grade) && (!subject || file.subject === subject))
    .map((file) => {
      const questions = byFile.get(file.id) ?? [];
      const matchesFile = [file.title, file.topic, ...file.versions.map((version) => version.original_name)].some(matches);
      return { file, matchesFile, questions: matchesFile ? questions : questions.filter((question) => matches(question.prompt)) };
    })
    .filter(({matchesFile, questions}) => matchesFile || questions.length)
    .sort((a, b) => a.file.title.localeCompare(b.file.title, 'vi', { numeric: true }));
  return <div className="page"><PageHeading title="Ngân hàng câu hỏi" action={<Link className="button button-primary" to="/teacher/imports"><Plus size={17} />Nhập từ tệp</Link>}>
    Mở tệp theo tên đã đặt khi tải lên để xem và sửa câu hỏi.
  </PageHeading>
  <Panel title={source ? 'Câu hỏi của phiên bản đã chọn' : 'Tệp đã tải lên'} icon={Database}
    action={source ? <Button variant="text" onClick={() => setParameters({})}>Xem mọi nguồn</Button> : undefined}>
    <div className="table-tools"><label className="search"><Search size={17} /><input aria-label="Tìm tệp hoặc câu hỏi" value={search}
      onChange={(event) => setSearch(event.target.value)} placeholder="Tìm tên tệp, câu hỏi hoặc chủ đề…" /></label>
      <select aria-label="Khối" value={grade} onChange={(event) => setGrade(event.target.value)}><option value="">Tất cả khối</option>
        {grades.map((item) => <option key={item} value={item}>Khối {item}</option>)}</select>
      <select aria-label="Môn học" value={subject} onChange={(event) => setSubject(event.target.value)}><option value="">Tất cả môn</option>
        {Object.entries(subjects).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></div>
    <ErrorBox error={data.error ?? sources.error} retry={() => { void data.refetch(); void sources.refetch(); }} />
    {(data.isPending || sources.isPending) && <Loading />}
    {data.isSuccess && sources.isSuccess && !files.length && <Empty title="Không tìm thấy tệp phù hợp" icon={Database} />}
    {files.map(({file, questions}) => <details className="file-table-item" key={file.id} open={source ? true : undefined}>
        <summary>
          <div className="file-row-info"><Database size={18} /><span><b>{file.title}</b>
            <small>Khối {file.grade} · {subjects[file.subject]}</small></span></div>
          <Status>{questions.length} câu</Status><ChevronDown size={16} />
        </summary>
        {data.isSuccess && questions.length === 0 && <Empty title="Chưa có câu hỏi đã duyệt" />}
        {questions.map((item) => <details className="question-disclosure" key={item.id}>
          <summary><span>{item.source_label}</span><span className="question-preview-text">{item.prompt}</span>
            <Status tone={item.archived_at || item.source_archived ? 'neutral' : 'success'}>{item.archived_at || item.source_archived ? 'Đã lưu trữ' : 'Đã duyệt'}</Status><ChevronDown size={16} /></summary>
          <div className="bank-detail"><p>{questionKinds[item.kind]} · Khối {item.grade} · {item.topic} · Phiên bản câu hỏi {item.revision}</p>
            <TextLink to={'/teacher/imports/' + item.file_version_id}>Nguồn {item.source_title}</TextLink>
            {!item.archived_at && !item.source_archived && <div className="row-actions">
              <Button variant="secondary" onClick={() => { edit.reset(); setDraft({ ...item, issues: [] }); }}>Sửa câu hỏi</Button>
              <Button variant="text" onClick={() => { hide.reset(); setArchive(item); }}>Lưu trữ câu</Button>
            </div>}
          </div>
        </details>)}
      </details>)}
  </Panel>
  {draft && <Dialog title={'Sửa ' + draft.source_label} close={() => { if (!edit.isPending) setDraft(null); }} wide>
    <QuestionFields value={draft} versionId={draft.file_version_id} change={(next) => setDraft({ ...draft, ...next })} />
    <ErrorBox error={edit.error} /><div className="form-actions">
      <Button variant="secondary" onClick={() => setDraft(null)} disabled={edit.isPending}>Hủy</Button>
      <Button disabled={edit.isPending} onClick={() => edit.mutate({ p_id: draft.id, p_expected: draft.revision, p_data: draft },
        { onSuccess: () => { setDraft(null); toast('Đã lưu phiên bản câu hỏi mới.'); } })}>Lưu phiên bản mới</Button></div>
  </Dialog>}
  {archive && <Confirm title="Lưu trữ câu hỏi" pending={hide.isPending} error={hide.error} onClose={() => setArchive(null)}
    onConfirm={() => hide.mutate({ p_id: archive.id }, { onSuccess: () => { setArchive(null); toast('Đã lưu trữ câu hỏi.'); } })}>
    Câu này sẽ rời danh sách dùng để công bố bài mới. Các lượt làm trước đó vẫn dùng phiên bản đã lưu.
  </Confirm>}
  </div>;
}

export function AdminPage() {
  const data = useData<Account[]>(['teachers'], 'mint_admin_teachers');
  const save = useRpcAction('mint_admin_teacher', [['teachers']]);
  const toast = useToast();
  const [editor, setEditor] = useState<{ email: string; name: string; active: boolean } | null>(null);
  return <div className="page"><PageHeading title="Tài khoản giáo viên" action={<Button onClick={() => { save.reset(); setEditor({ email: '', name: '', active: true }); }}>
    <Plus size={18} />Cấp quyền giáo viên</Button>}>Tài khoản cần đăng nhập Google lần đầu trước khi cấp quyền.</PageHeading>
    <Panel title="Giáo viên" icon={ShieldCheck}>
      <ErrorBox error={data.error} retry={() => void data.refetch()} />{data.isPending && <Loading />}
      {data.data?.length === 0 && <Empty title="Chưa có tài khoản giáo viên" icon={Users} />}
      {data.data?.map((person) => <div key={person.id} className="list-row"><div><strong>{person.full_name}</strong><small>{person.email}</small></div>
        <Status tone={person.status === 'active' ? 'success' : 'warning'}>{accountLabels[person.status]}</Status>
        <Button variant="secondary" onClick={() => { save.reset(); setEditor({ email: person.email, name: person.full_name, active: person.status === 'active' }); }}>Cập nhật</Button>
        <PermanentDelete kind="teacher" id={person.id} label={person.email} />
      </div>)}
    </Panel>
    {editor && <Dialog title="Quyền giáo viên" close={() => { if (!save.isPending) setEditor(null); }}>
      <form className="stack" onSubmit={(event) => { event.preventDefault(); save.mutate({ p_email: editor.email, p_name: editor.name, p_active: editor.active },
        { onSuccess: () => { setEditor(null); toast('Đã cập nhật tài khoản giáo viên.'); } }); }}>
        <Field label="Gmail"><input type="email" required value={editor.email} onChange={(event) => setEditor({ ...editor, email: event.target.value })} /></Field>
        <Field label="Họ tên"><input required minLength={2} maxLength={100} value={editor.name} onChange={(event) => setEditor({ ...editor, name: event.target.value })} /></Field>
        <label className="check-option"><input type="checkbox" checked={editor.active} onChange={(event) => setEditor({ ...editor, active: event.target.checked })} />Đang hoạt động</label>
        <ErrorBox error={save.error} /><div className="form-actions"><Button disabled={save.isPending} type="submit">Lưu tài khoản</Button></div>
      </form>
    </Dialog>}
  </div>;
}
