import { useRef, useState } from 'react';
import {
  ArrowDownToLine, ArrowRight, BadgeCheck, BookOpenCheck, Check, ChevronDown, CircleHelp, CloudUpload, FileCheck2,
  FilePlus2, FileSearch, Files, FileSpreadsheet, FileText, FolderOpen, ListChecks, Plus, ScanText, Search, ShieldCheck,
  Upload, X,
} from 'lucide-react';
import { Link, useNavigate } from 'react-router-dom';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Button, Dialog, Empty, ErrorBox, Loading, Notice, PageHeading, Panel, Stat, Status, TextLink, useToast } from '../../components/ui';
import { useSession } from '../../features/authentication/session';
import { acceptSource } from '../../features/file-import/parser';
import { BatchImport } from '../../features/file-import/BatchImport';
import { MetadataFields, ReviewQuestions, reviewPayload, reviewRows } from '../../features/file-import/FileFields';
import { batchLimit, initialMetadata, metadata, readSources, stageSource } from '../../features/file-import/source';
import type { Metadata, Preview, UploadProgress } from '../../features/file-import/source';
import { PermanentDelete, StorageCleanup } from '../../features/management/PermanentDelete';
import { QuestionFields } from '../../features/file-import/QuestionFields';
import { signedUrl, useData, useRpcAction } from '../../lib/api';
import { countFormat, date, grades, subjects } from '../../lib/domain';
import type { Activity, ClassRoom, FileVersion, ImportReview, SourceFile } from '../../lib/domain';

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
  { icon: Upload, title: 'Tải tệp lên', description: 'Chọn một hoặc nhiều tệp rồi đặt phạm vi lớp.' },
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
    const previous = canSave && !replacement && !replaceFile ? previews : [];
    if (previous.length + all.length > (replacement ? 1 : batchLimit)) {
      setReadError(new Error('Chọn tối đa ' + (replacement ? 'một tệp thay thế.' : batchLimit + ' tệp mỗi lần.')));
      return;
    }
    if (!all.length) return;
    setReading(true);
    try {
      const batch = [...previous, ...await readSources(all, replacement)];
      if (batch.length > 1 && canSave) window.scrollTo(0, 0);
      setPreviews(batch);
      setReplaceFile(replacement);
      if (replacement && batch[0]?.data?.items.length && canSave) setSelected(batch[0]);
    } finally { setReading(false); }
  }
  function choose(source: SourceFile | null = null) {
    replace.current = source;
    const picker = input.current;
    if (picker) { picker.multiple = !source; picker.click(); }
  }
  if (canSave && previews.length > 1 && !replaceFile) {
    if (rooms.isPending) return <Loading label="Đang tải danh sách lớp" />;
    if (!rooms.data && rooms.error) return <ErrorBox error={rooms.error} retry={() => void rooms.refetch()} />;
    return <BatchImport previews={previews} rooms={activeRooms} close={() => setPreviews([])} />;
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
            <p>{canSave ? 'hoặc chọn nhiều tệp để lưu và duyệt cùng lúc' : 'hoặc chọn tệp từ thiết bị của bạn'}</p>
            <Button variant="secondary" onClick={() => choose()} disabled={busy}><Upload size={16} />Chọn tệp</Button>
            <div className="format-row">{['DOCX', 'PDF', 'XLSX', 'CSV', 'TXT', 'JSON'].map((type) => <span key={type}>{type}</span>)}</div>
            <small>Tối đa {batchLimit} tệp mỗi lần · 10 MB mỗi tệp</small>
          </div>
          {!canSave && <p className="local-note"><ShieldCheck size={17} /><span>Đọc tệp trên thiết bị. <Link to="/login">Kết nối Supabase</Link> để lưu và công bố.</span></p>}
          <ErrorBox error={readError ?? rooms.error} />
          {reading && <Loading label="Đang trích xuất câu hỏi" />}
          {previews.map((preview) => <div className="file-preview" key={preview.key}>
            <div className="file-preview-head"><span className="row-file-icon"><FileText size={20} /></span><div><b>{preview.file.name}</b>
              {preview.data && <small>{preview.data.items.length} mục phát hiện · {preview.data.items.filter(({ data }) => data.issues.length).length} mục cần đối chiếu</small>}</div>
              {canSave && !!preview.data?.items.length && <Button className="preview-save" variant="secondary" disabled={reading} onClick={() => setSelected(preview)}>
                <FolderOpen size={17} />{replaceFile ? 'Lưu phiên bản' : 'Phân loại và lưu'}</Button>}
              <Button className="preview-remove" variant="text" disabled={reading} aria-label={'Bỏ ' + preview.file.name} onClick={() => setPreviews((items) => items.filter((item) => item.key !== preview.key))}><X size={17} /></Button>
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
  const progress = useRef<UploadProgress>({});
  const [details, setDetails] = useState(() => initialMetadata(preview.file, rooms, replacement));
  const [validate, setValidate] = useState(false);
  const save = useMutation({
    mutationFn: (details: Metadata) => stageSource(preview, details, progress.current, replacement),
    onSuccess: async (id) => { await onSaved(); navigate('/teacher/imports/' + id); },
  });
  return <Dialog title={replacement ? 'Lưu phiên bản thay thế' : 'Phân loại tệp nguồn'} close={() => { if (!save.isPending) close(); }} wide>
    <form className="stack" onSubmit={(event) => {
      event.preventDefault();
      setValidate(true);
      const parsed = metadata.safeParse(details);
      if (parsed.success && !save.isPending) save.mutate(parsed.data);
    }}>
      <p className="form-file-label"><FileText size={18} />{preview.file.name}</p>
      {replacement ? <Notice>Phiên bản mới dùng thông tin phân loại và phạm vi lớp của “{replacement.title}”. Các đề đang công bố giữ nội dung hiện có.</Notice>
        : <fieldset className="stack" disabled={save.isPending || (save.isError && Boolean(progress.current.record))}>
          <MetadataFields value={details} change={setDetails} rooms={rooms} validate={validate} />
        </fieldset>}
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
  const [items, setItems] = useState(() => reviewRows(data.items));
  const [confirming, setConfirming] = useState(false);
  const [saved, setSaved] = useState(data.file.status === 'approved');
  const save = useRpcAction<number>('mint_confirm_file', [['files'], ['questions'], ['file-review', data.file.id]]);
  const toast = useToast();
  const status = saved ? 'approved' : data.file.status;
  const draft = status === 'review' && !data.source.archived_at;
  const included = items.filter((item) => item.include).length;
  const [uploading, setUploading] = useState(false);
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
      action={<Button disabled={!included || uploading} onClick={() => { save.reset(); setConfirming(true); }}><Check size={18} />Xác nhận duyệt</Button>}>
      <fieldset disabled={uploading}><ReviewQuestions items={items} version={data.file.id} change={setItems} onUploading={setUploading} /></fieldset>
    </Panel>}
    {!draft && !saved && <Panel title="Trạng thái trích xuất" icon={CircleHelp}><Empty icon={FileSearch} title={status === 'uploading' ? 'Tệp chưa tải đầy đủ' : 'Chưa có bản duyệt'}>
      Kiểm tra các thông báo trên và tải lại tệp ở kho đề nếu cần.
    </Empty></Panel>}
    {confirming && <Dialog title="Xác nhận lưu câu hỏi" close={() => { if (!save.isPending) setConfirming(false); }}>
      <p>Lưu {included} câu vào ngân hàng. Bạn sẽ chọn lớp và thời điểm trong bước công bố bài.</p>
      <ErrorBox error={save.error} /><div className="form-actions"><Button variant="secondary" disabled={save.isPending} onClick={() => setConfirming(false)}>Kiểm tra lại</Button>
      <Button disabled={save.isPending} onClick={() => save.mutate(reviewPayload(data.file.id, items), { onSuccess: (count) => { setSaved(true); setConfirming(false); toast('Đã duyệt ' + count + ' câu hỏi.'); } })}>{save.isPending ? 'Đang lưu…' : 'Duyệt và lưu'}</Button></div>
    </Dialog>}
  </>;
}
