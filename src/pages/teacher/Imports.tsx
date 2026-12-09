import { useRef, useState } from 'react';
import {
  ArrowDownToLine, ArrowRight, BadgeCheck, BookOpenCheck, Check, ChevronDown, CircleHelp, CloudUpload, FileCheck2,
  FilePlus2, FileSearch, Files, FileSpreadsheet, FileText, FolderOpen, ListChecks, Plus, ScanText, Search, ShieldCheck,
  Upload, X,
} from 'lucide-react';
import { Link, useNavigate } from 'react-router-dom';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { useForm } from 'react-hook-form';
import { z } from 'zod';
import { zodResolver } from '@hookform/resolvers/zod';
import { Button, Dialog, Empty, ErrorBox, Field, Loading, Notice, PageHeading, Panel, Stat, Status, TextLink, useToast } from '../../components/ui';
import { useSession } from '../../features/authentication/session';
import { acceptSource, parseFile } from '../../features/file-import/parser';
import type { ParsedFile } from '../../features/file-import/parser';
import { PermanentDelete, StorageCleanup } from '../../features/management/PermanentDelete';
import { QuestionFields } from '../../features/file-import/QuestionFields';
import { rpc, signedUrl, upload, useData, useRpcAction } from '../../lib/api';
import { countFormat, date, difficulties, grades, purposes, subjects } from '../../lib/domain';
import type { Activity, ClassRoom, FileVersion, ImportReview, QuestionData, SourceFile } from '../../lib/domain';

type Preview = { key: string; file: File; data: ParsedFile | null; error: unknown };
const metadata = z.object({
  title: z.string().trim().min(1, 'Nhập tên đề.').max(140),
  grade: z.enum(['6', '7', '8', '9']),
  subject: z.enum(['science', 'physics', 'chemistry', 'biology']),
  topic: z.string().trim().min(1, 'Nhập chủ đề.').max(100),
  purpose: z.enum(['practice', 'exam', 'assignment', 'bank']),
  difficulty: z.enum(['recognition', 'understanding', 'application', 'advanced']),
  classes: z.array(z.string()).min(1, 'Chọn lớp được phép sử dụng.'),
});
type Metadata = z.infer<typeof metadata>;
type Registration = { id: string; source_id: string; path: string };

export function FileBanner() {
  return <section className="file-banner">
    <div className="banner-copy">
      <div className="banner-label"><FileCheck2 size={16} /> NHẬP ĐỀ BÀI</div>
      <h2>Biến đề có sẵn thành<br className="wide-break" /> bài luyện tập</h2>
      <p>Tải tài liệu, kiểm tra câu hỏi đã trích xuất và công bố cho đúng lớp.</p>
    </div>
    <div className="hero-art" aria-hidden="true">
      <span className="art-grid" /><span className="art-orbit orbit-one" /><span className="art-orbit orbit-two" />
      <span className="art-twinkle a"><Plus size={19} /></span><span className="art-twinkle b"><Plus size={13} /></span><span className="art-dot" />
      <div className="art-file art-file-back"><span /><span /><span /></div>
      <div className="art-file art-file-front"><div className="file-art-caption"><ScanText size={22} /></div>
        <i /><i /><i /><i /><i /></div>
      <div className="art-check"><Check size={29} strokeWidth={2.65} /></div>
    </div>
  </section>;
}
const steps = [
  { icon: Upload, title: 'Tải tệp lên', description: 'Chọn tài liệu và phạm vi lớp học.' },
  { icon: FileSearch, title: 'Trích xuất câu hỏi', description: 'Đọc nội dung, phương án và đáp án có sẵn.' },
  { icon: ListChecks, title: 'Kiểm tra và duyệt', description: 'Sửa nội dung và xác nhận trước khi lưu.' },
  { icon: BookOpenCheck, title: 'Công bố cho lớp', description: 'Chọn thời điểm học sinh có thể bắt đầu.' },
];
function ImportGuide() {
  return <div className="import-sidebar">
    <Panel className="guide-panel" title="Quy trình nhập đề" icon={ListChecks}>
      <ol className="guide-steps">{steps.map(({ icon: Icon, title, description }) => <li key={title}>
        <span className="step-icon"><Icon size={17} strokeWidth={1.9} /></span>
        <div><b>{title}</b><p>{description}</p></div>
      </li>)}</ol>
    </Panel>
    <Panel className="template-panel" title="Tệp mẫu" icon={FilePlus2}>
      <a href={import.meta.env.BASE_URL + 'mau-de-word.docx'} download className="template-link"><FileText size={17} />Mẫu Word<ArrowDownToLine size={15} /></a>
      <a href={import.meta.env.BASE_URL + 'mau-de-excel.xlsx'} download className="template-link"><FileSpreadsheet size={17} />Mẫu Excel<ArrowDownToLine size={15} /></a>
    </Panel>
  </div>;
}
const statuses: Record<FileVersion['status'], { label: string; tone: 'warning' | 'success' | 'info' | 'error' }> = {
  uploading: { label: 'Đang tải', tone: 'info' }, review: { label: 'Chờ duyệt', tone: 'warning' },
  approved: { label: 'Đã duyệt', tone: 'success' }, failed: { label: 'Cần xử lý', tone: 'error' },
};
export default function Imports() {
  const { account, configured } = useSession();
  const files = useData<SourceFile[]>(['files'], 'mint_files', {}, Boolean(account));
  const rooms = useData<ClassRoom[]>(['classes'], 'mint_classes', {}, Boolean(account));
  const publications = useData<Activity[]>(['activities', 'teacher', 'sources'], 'mint_activities', {}, Boolean(account));
  const [previews, setPreviews] = useState<Preview[]>([]);
  const [reading, setReading] = useState(false);
  const [drop, setDrop] = useState(false);
  const [readError, setReadError] = useState<unknown>(null);
  const [selected, setSelected] = useState<Preview | null>(null);
  const replace = useRef<SourceFile | null>(null);
  const [replaceFile, setReplaceFile] = useState<SourceFile | null>(null);
  const input = useRef<HTMLInputElement>(null);
  const toast = useToast();
  const cache = useQueryClient();
  const list = files.data ?? [];
  const activeRooms = (rooms.data ?? []).filter((room) => !room.archived_at);
  const activeVersions = list.filter((file) => !file.archived_at).flatMap((file) => file.versions);
  const reviewCount = activeVersions.filter((version) => version.status === 'review').length;
  const bankCount = activeVersions.reduce((sum, version) => sum + version.approved, 0);
  const submitted = activeVersions.filter((version) => version.status !== 'uploading').length;
  const canSave = configured && Boolean(account) && account?.role === 'teacher';
  const busy = reading || Boolean(selected);

  async function read(files: FileList | File[], replacement: SourceFile | null = null) {
    if (reading) return;
    setReadError(null);
    const all = Array.from(files);
    if (all.length > (replacement ? 1 : 5)) { setReadError(new Error('Chọn tối đa ' + (replacement ? 'một tệp thay thế.' : '5 tệp mỗi lần.'))); return; }
    if (!all.length) return;
    setReading(true);
    try {
      const batch: Preview[] = [];
      for (const file of all) {
        const key = crypto.randomUUID();
        try { batch.push({ key, file, data: await parseFile(file, replacement?.difficulty), error: null }); }
        catch (error) { batch.push({ key, file, data: null, error }); }
      }
      setPreviews(batch);
      setReplaceFile(replacement);
      if (replacement && batch[0]?.data && canSave) setSelected(batch[0]);
    } finally { setReading(false); }
  }
  function choose(source: SourceFile | null = null) {
    replace.current = source;
    const picker = input.current;
    if (picker) { picker.multiple = !source; picker.click(); }
  }
  return <div className="page import-page">
    <PageHeading title="Kho đề tải lên" action={<Button onClick={() => choose()} disabled={busy}><Plus size={19} />Tải tệp lên</Button>}>
      Tải và quản lý tài liệu dùng cho bài luyện tập, bài kiểm tra và bài tập giao cho lớp.
    </PageHeading>
    <FileBanner />
    <div className="stats-grid import-stats">
      <Stat label="Tệp nguồn" value={canSave && files.isSuccess ? countFormat.format(submitted) : '—'} icon={Files} tone="blue" />
      <Stat label="Tệp chờ giáo viên duyệt" value={canSave && files.isSuccess ? countFormat.format(reviewCount) : '—'} icon={FileSearch} tone="amber" />
      <Stat label="Câu hỏi đã duyệt" value={canSave && files.isSuccess ? countFormat.format(bankCount) : '—'} icon={BadgeCheck} tone="mint" />
    </div>
    <div className="import-grid">
      <div className="import-main">
        <Panel title="Tải tài liệu mới" icon={CloudUpload} className="upload-panel">
          <input className="visually-hidden" tabIndex={-1} ref={input} type="file" accept={acceptSource} multiple
            aria-label="Chọn tệp đề" onChange={(event) => {
              const list = Array.from(event.target.files ?? []);
              event.target.value = '';
              void read(list, replace.current);
            }} />
          <div className={'dropzone' + (drop ? ' is-dragging' : '')}
            onDragOver={(event) => { event.preventDefault(); if (!busy) setDrop(true); }}
            onDragLeave={(event) => { if (!(event.relatedTarget instanceof Node) || !event.currentTarget.contains(event.relatedTarget)) setDrop(false); }}
            onDrop={(event) => { event.preventDefault(); setDrop(false); if (!busy) void read(event.dataTransfer.files); }}>
            <span className="drop-icon"><CloudUpload size={28} strokeWidth={1.65} /></span>
            <h3>{reading ? 'Đang đọc tài liệu…' : 'Kéo và thả tệp vào đây'}</h3>
            <p>hoặc chọn tệp từ thiết bị của bạn</p>
            <Button variant="secondary" onClick={() => choose()} disabled={busy}><Upload size={16} />Chọn tệp</Button>
            <div className="format-row">{['DOCX', 'PDF', 'XLSX', 'CSV', 'TXT', 'JSON'].map((type) => <span key={type}>{type}</span>)}</div>
            <small>Tối đa 10 MB mỗi tệp</small>
          </div>
          {!canSave && <p className="local-note"><ShieldCheck size={17} /><span>Đọc tệp trên thiết bị. <Link to="/login">Kết nối Supabase</Link> để lưu và công bố.</span></p>}
          <ErrorBox error={readError ?? rooms.error} />
          {reading && <Loading label="Đang trích xuất câu hỏi" />}
          {previews.map((preview) => <div className="file-preview" key={preview.key}>
            <div className="file-preview-head"><span className="row-file-icon"><FileText size={20} /></span><div><b>{preview.file.name}</b>
              {preview.data && <small>{preview.data.items.length} mục phát hiện · {preview.data.items.filter(({ data }) => data.issues.length).length} mục cần đối chiếu</small>}</div>
              {canSave && preview.data && <Button className="preview-save" variant="secondary" onClick={() => setSelected(preview)}>
                <FolderOpen size={17} />{replaceFile ? 'Lưu phiên bản' : 'Phân loại và lưu'}</Button>}
              <Button className="preview-remove" variant="text" aria-label={'Bỏ ' + preview.file.name} onClick={() => setPreviews((items) => items.filter((item) => item.key !== preview.key))}><X size={17} /></Button>
            </div>
            <ErrorBox error={preview.error} />
            {preview.data && <>
              {preview.data.warnings.map((warning) => <Notice key={warning}>{warning}</Notice>)}
              <div className="preview-questions">
                {preview.data.items.map((item) => <details key={item.ordinal} className="question-disclosure">
                  <summary><span>{item.source}</span><span className="question-preview-text">{item.data.prompt || 'Nội dung cần kiểm tra'}</span>
                    {item.data.issues.length > 0 && <Status tone="warning">Cần kiểm tra</Status>}<ChevronDown size={16} /></summary>
                  <QuestionFields value={item.data} images={preview.data?.images} change={(draft) => setPreviews((old) => old.map((file) =>
                    file.key !== preview.key || !file.data ? file : {
                      ...file, data: { ...file.data, items: file.data.items.map((i) => i.ordinal === item.ordinal ? { ...i, data: draft } : i) },
                    }))} />
                </details>)}
              </div>
            </>}
          </div>)}
        </Panel>
      </div>
      <ImportGuide />
    </div>
    <FileLibrary list={list} ready={canSave} loading={canSave && files.isPending} error={files.error}
      publishedIds={new Set(publications.data?.filter((item) => item.state === 'published').flatMap((item) => item.source_ids))}
      retry={() => void files.refetch()} onReplace={(source) => { if (!busy) choose(source); }} />
    {selected?.data && <SaveImport key={selected.key} preview={selected} rooms={activeRooms} replacement={replaceFile} close={() => setSelected(null)}
      onSaved={async () => {
        setSelected(null);
        setPreviews((items) => items.filter((item) => item.key !== selected.key));
        await cache.invalidateQueries({ queryKey: ['files'] });
        toast('Đã lưu tệp nguồn.');
      }} />}
  </div>;
}

function FileLibrary({ list, ready, loading, error, publishedIds, retry, onReplace }: {
  list: SourceFile[]; ready: boolean; loading: boolean; error: unknown; publishedIds: ReadonlySet<string>;
  retry: () => void; onReplace: (source: SourceFile) => void;
}) {
  const [search, setSearch] = useState('');
  const [grade, setGrade] = useState('');
  const [subject, setSubject] = useState('');
  const [display, setDisplay] = useState('active');
  const [archive, setArchive] = useState<SourceFile | null>(null);
  const [downloadError, setDownloadError] = useState<unknown>(null);
  const move = useRpcAction('mint_archive_file', [['files'], ['questions']]);
  const toast = useToast();
  const filter = search.trim().toLocaleLowerCase('vi');
  const matching = list.filter((file) => (!grade || String(file.grade) === grade) && (!subject || file.subject === subject)
    && (display === 'all' || (display === 'active' ? !file.archived_at : Boolean(file.archived_at)))
    && (!filter || [file.title, file.topic, ...file.versions.map((version) => version.original_name)].some((name) => name.toLocaleLowerCase('vi').includes(filter))));
  return <Panel title="Tệp đã tải lên" description="Tìm tệp nguồn, theo dõi kết quả trích xuất và mở bản duyệt." icon={Files} className="file-library">
    <div className="table-tools">
      <label className="search"><Search size={17} /><input aria-label="Tìm theo tên tệp hoặc chủ đề" value={search}
        onChange={(event) => setSearch(event.target.value)} placeholder="Tìm tệp hoặc chủ đề…" /></label>
      <select aria-label="Lọc khối" value={grade} onChange={(event) => setGrade(event.target.value)}><option value="">Tất cả khối</option>
        {grades.map((item) => <option key={item} value={item}>Khối {item}</option>)}</select>
      <select aria-label="Lọc môn" value={subject} onChange={(event) => setSubject(event.target.value)}><option value="">Tất cả môn</option>
        {Object.entries(subjects).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select>
      <select aria-label="Lọc trạng thái lưu trữ" value={display} onChange={(event) => setDisplay(event.target.value)}>
        <option value="active">Hiện hành</option><option value="archived">Đã lưu trữ</option><option value="all">Mọi trạng thái</option></select>
    </div>
    <ErrorBox error={error || downloadError} retry={error ? retry : undefined} />
    {loading && <Loading />}
    {!loading && !error && !matching.length && <Empty icon={FolderOpen} title={list.length ? 'Không tìm thấy tệp phù hợp' : ready ? 'Chưa có tệp nguồn' : 'Chưa có tệp đã lưu'}>
      {list.length ? 'Điều chỉnh bộ lọc hoặc từ khóa để xem thêm kết quả.' : ready ? 'Tải tài liệu đầu tiên để bắt đầu nhập câu hỏi.' : 'Tệp nguồn sẽ xuất hiện sau khi kết nối và lưu tài liệu.'}
    </Empty>}
    <StorageCleanup />
    {matching.map((source) => <details className="file-table-item" key={source.id}>
      <summary><div className="file-row-info"><span className="row-file-icon"><FileText size={20} /></span>
        <span><b>{source.title}</b><small>{source.topic} · Khối {source.grade} · {subjects[source.subject]}</small></span></div>
        <span className="file-row-scope">{source.classes.map((room) => room.name).join(', ')}</span>
        {source.archived_at ? <Status>Đã lưu trữ</Status> : source.versions[0] &&
          <Status tone={statuses[source.versions[0].status].tone}>{statuses[source.versions[0].status].label}</Status>}
        <ChevronDown size={16} />
      </summary>
      <div className="version-list">
        {source.versions.map((version) => <div key={version.id} className="version-row">
          <div><strong>{version.original_name}</strong><small>Phiên bản {version.version} · {date(version.created_at)} · {countFormat.format(version.size_bytes / 1024)} KB</small></div>
          <small>{version.detected} phát hiện · {version.approved} đã duyệt · {version.needs_review} cần duyệt
            {publishedIds.has(version.id) && <Status tone="success">Đang dùng trong bài công bố</Status>}</small>
          <div className="row-actions">
            <Button variant="secondary" onClick={() => {
              setDownloadError(null);
              void signedUrl('mint-source', version.storage_path, true).then((url) => { window.location.assign(url); }).catch(setDownloadError);
            }}><ArrowDownToLine size={16} />Tệp gốc</Button>
            <Link className="button button-secondary" to={'/teacher/imports/' + version.id}>{version.status === 'review' && !source.archived_at ? 'Duyệt câu hỏi' : 'Xem chi tiết'} <ArrowRight size={16} /></Link>
          </div>
        </div>)}
        {!source.archived_at && <div className="row-actions">
          <Button variant="text" onClick={() => onReplace(source)}>Thêm phiên bản thay thế</Button>
          <Button variant="text" onClick={() => setArchive(source)}>Lưu trữ tệp</Button>
        </div>}
        <PermanentDelete kind="file" id={source.id} label={source.title} />
      </div>
    </details>)}
    {archive && <Dialog title="Lưu trữ tệp nguồn" close={() => { if (!move.isPending) setArchive(null); }}>
      <p>Các lượt làm và bản đề đã công bố vẫn giữ phiên bản câu hỏi hiện có. Tệp này sẽ rời danh sách nguồn cho bài mới.</p>
      <ErrorBox error={move.error} /><div className="form-actions"><Button variant="secondary" onClick={() => setArchive(null)} disabled={move.isPending}>Quay lại</Button>
        <Button variant="danger" onClick={() => move.mutate({ p_id: archive.id }, { onSuccess: () => { setArchive(null); toast('Đã lưu trữ tệp.'); } })} disabled={move.isPending}>Lưu trữ</Button></div>
    </Dialog>}
  </Panel>;
}

function SaveImport({ preview, rooms, replacement, close, onSaved }: {
  preview: Preview; rooms: ClassRoom[]; replacement: SourceFile | null; close: () => void; onSaved: () => Promise<void>;
}) {
  const navigate = useNavigate();
  const saved = useRef<Registration | null>(null);
  const sourceUploaded = useRef(false);
  const imagePaths = useRef(new Map<string, string>());
  const form = useForm<Metadata>({ resolver: zodResolver(metadata), defaultValues: {
    title: preview.file.name.replace(/\.[^.]+$/, '').slice(0, 140), grade: String(replacement?.grade ?? rooms[0]?.grade ?? 6) as Metadata['grade'],
    subject: replacement?.subject ?? 'science', topic: replacement?.topic ?? '', purpose: replacement?.purpose ?? 'practice',
    difficulty: replacement?.difficulty ?? 'recognition', classes: replacement?.classes.map((item) => item.id) ?? [],
  } });
  const grade = form.watch('grade');
  const save = useMutation({ mutationFn: async (details: Metadata) => {
    if (!preview.data) throw new Error('Không có kết quả trích xuất.');
    if (!saved.current) saved.current = await rpc<Registration>('mint_register_file', {
      p_name: preview.file.name, p_title: details.title, p_grade: Number(details.grade), p_subject: details.subject, p_topic: details.topic,
      p_purpose: details.purpose, p_difficulty: details.difficulty, p_size: preview.file.size, p_classes: details.classes, p_replace: replacement?.id ?? null,
    });
    const record = saved.current;
    if (!sourceUploaded.current) {
      await upload('mint-source', record.path, preview.file, 'application/octet-stream', true);
      sourceUploaded.current = true;
    }
    const referenced = new Set(preview.data.items.flatMap((item) => item.data.assets));
    for (const token of referenced) {
      const blob = preview.data.images.get(token);
      if (!blob || imagePaths.current.has(token)) continue;
      const path = record.id + '/' + crypto.randomUUID() + (blob.type === 'image/png' ? '.png' : '.jpg');
      await upload('mint-assets', path, blob, blob.type);
      imagePaths.current.set(token, path);
    }
    const items = preview.data.items.map((item) => ({ ...item, data: {
      ...item.data, difficulty: item.data.difficulty === (replacement?.difficulty ?? 'recognition') ? details.difficulty : item.data.difficulty,
      assets: item.data.assets.flatMap((asset) => imagePaths.current.get(asset) ?? []),
    } }));
    await rpc('mint_stage_file', { p_version: record.id, p_items: items, p_warnings: preview.data.warnings });
    return record.id;
  }, onSuccess: async (id) => { await onSaved(); navigate('/teacher/imports/' + id); } });
  return <Dialog title={replacement ? 'Lưu phiên bản thay thế' : 'Phân loại tệp nguồn'} close={() => { if (!save.isPending) close(); }} wide>
    <form className="stack" onSubmit={form.handleSubmit((values) => save.mutate(values))}>
      <p className="form-file-label"><FileText size={18} />{preview.file.name}</p>
      {replacement ? <Notice>Phiên bản mới dùng thông tin phân loại và phạm vi lớp của “{replacement.title}”. Các đề đang công bố giữ nội dung hiện có.</Notice> : <>
        {!rooms.length && <Notice>Tạo lớp trước khi lưu tệp. <Link to="/teacher/classes">Mở quản lý lớp</Link></Notice>}
        <Field label="Tên đề" hint={form.formState.errors.title?.message}><input {...form.register('title')} /></Field>
        <div className="form-grid two">
          <Field label="Khối"><select {...form.register('grade', { onChange: () => form.setValue('classes', []) })}>
            {grades.map((value) => <option value={value} key={value}>Khối {value}</option>)}</select></Field>
          <Field label="Môn học"><select {...form.register('subject')}>{Object.entries(subjects).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
        </div>
        <Field label="Chủ đề" hint={form.formState.errors.topic?.message}><input placeholder="Nhập chủ đề của tài liệu" {...form.register('topic')} /></Field>
        <div className="form-grid two">
          <Field label="Loại đề"><select {...form.register('purpose')}>{Object.entries(purposes).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
          <Field label="Độ khó mặc định"><select {...form.register('difficulty')}>{Object.entries(difficulties).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
        </div>
        <fieldset className="fieldset"><legend>Phạm vi lớp được sử dụng</legend><div className="check-grid">
          {rooms.filter((room) => String(room.grade) === grade).map((room) => <label className="check-option" key={room.id}>
            <input type="checkbox" value={room.id} {...form.register('classes')} />{room.name}</label>)}
          {!rooms.some((room) => String(room.grade) === grade) && <small>Chưa có lớp trong khối này.</small>}
        </div>{form.formState.errors.classes && <small className="form-error">{form.formState.errors.classes.message}</small>}</fieldset>
      </>}
      <ErrorBox error={save.error} />
      <div className="form-actions"><Button variant="secondary" onClick={close} disabled={save.isPending}>Quay lại</Button>
        <Button type="submit" disabled={save.isPending || (!rooms.length && !replacement)}>{save.isPending ? 'Đang tải lên…' : 'Lưu và mở bản duyệt'}<ArrowRight size={17} /></Button></div>
    </form>
  </Dialog>;
}

export function ImportReviewPage({ version }: { version: string }) {
  const query = useData<ImportReview>(['file-review', version], 'mint_review_file', { p_version: version });
  return <div className="page">{query.isPending && <Loading />}{query.error && <ErrorBox error={query.error} retry={() => void query.refetch()} />}
    {query.data && <ImportReviewEditor key={query.data.file.id} data={query.data} />}</div>;
}
function ImportReviewEditor({ data }: { data: ImportReview }) {
  const [items, setItems] = useState(() => data.items.map((item) => ({ ...item, include: item.disposition !== 'skipped' })));
  const [confirming, setConfirming] = useState(false);
  const [saved, setSaved] = useState(data.file.status === 'approved');
  const save = useRpcAction<number>('mint_confirm_file', [['files'], ['questions'], ['file-review', data.file.id]]);
  const toast = useToast();
  const status = saved ? 'approved' : data.file.status;
  const draft = status === 'review' && !data.source.archived_at;
  const included = items.filter((item) => item.include).length;
  function update(id: string, draft: QuestionData) { setItems((current) => current.map((item) => item.id === id ? { ...item, draft } : item)); }
  return <>
    <TextLink to="/teacher/imports">Về kho đề tải lên</TextLink>
    <PageHeading title={data.source.title} action={<Status tone={statuses[status].tone}>{statuses[status].label}</Status>}>
      {data.file.original_name} · Khối {data.source.grade} · {subjects[data.source.subject]} · Phiên bản {data.file.version}
    </PageHeading>
    {data.file.warnings.map((warning) => <Notice key={warning}>{warning}</Notice>)}
    {saved && <Panel title="Đã lưu vào ngân hàng câu hỏi" icon={BadgeCheck}><p>Mở ngân hàng để xem câu đã duyệt hoặc tạo bài từ nguồn này.</p>
      <div className="row-actions"><TextLink to={'/teacher/question-bank?source=' + data.file.id}>Mở ngân hàng câu hỏi</TextLink>
        {data.source.purpose !== 'bank' && <TextLink to={'/teacher/' + data.source.purpose + '?source=' + data.file.id}>Tạo bài cho lớp</TextLink>}</div>
    </Panel>}
    {draft && <Panel title="Duyệt câu hỏi" description={included + ' / ' + items.length + ' mục được chọn. Có thể bỏ qua mục đọc sai và chỉnh đáp án còn thiếu.'} icon={ListChecks}
      action={<Button disabled={!included} onClick={() => { save.reset(); setConfirming(true); }}><Check size={18} />Xác nhận duyệt</Button>}>
      {items.map((item) => <details className="question-disclosure" key={item.id}>
        <summary><span>{item.source_label}</span><span className="question-preview-text">{item.draft.prompt || 'Nội dung cần kiểm tra'}</span>
          <Status tone={!item.include ? 'neutral' : item.draft.issues.length ? 'warning' : 'info'}>{!item.include ? 'Bỏ qua' : item.draft.issues.length ? 'Cần kiểm tra' : 'Được chọn'}</Status><ChevronDown size={16} /></summary>
        <label className="check-option review-include"><input type="checkbox" checked={item.include} onChange={(event) => {
          setItems((old) => old.map((row) => row.id === item.id ? { ...row, include: event.target.checked } : row));
        }} />Lưu câu này</label>
        <QuestionFields value={item.draft} change={(next) => update(item.id, next)} versionId={data.file.id} />
      </details>)}
    </Panel>}
    {!draft && !saved && <Panel title="Trạng thái trích xuất" icon={CircleHelp}><Empty icon={FileSearch} title={status === 'uploading' ? 'Tệp chưa tải đầy đủ' : 'Chưa có bản duyệt'}>
      Kiểm tra các thông báo trên và tải lại tệp ở kho đề nếu cần.
    </Empty></Panel>}
    {confirming && <Dialog title="Xác nhận lưu câu hỏi" close={() => { if (!save.isPending) setConfirming(false); }}>
      <p>Lưu {included} câu vào ngân hàng. Bạn sẽ chọn lớp và thời điểm trong bước công bố bài.</p>
      <ErrorBox error={save.error} /><div className="form-actions"><Button variant="secondary" disabled={save.isPending} onClick={() => setConfirming(false)}>Kiểm tra lại</Button>
      <Button disabled={save.isPending} onClick={() => save.mutate({ p_version: data.file.id, p_review: items.map((item) => ({
        id: item.id, include: item.include, data: item.draft,
      })) }, { onSuccess: (count) => { setSaved(true); setConfirming(false); toast('Đã duyệt ' + count + ' câu hỏi.'); } })}>{save.isPending ? 'Đang lưu…' : 'Duyệt và lưu'}</Button></div>
    </Dialog>}
  </>;
}
