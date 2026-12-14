import { useEffect, useRef, useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { ArrowLeft, BadgeCheck, Check, ChevronRight, Copy, FileText, Files, ListChecks, LoaderCircle, Plus, X } from 'lucide-react';
import { Button, Confirm, Dialog, ErrorBox, IconButton, Notice, PageHeading, Panel, Status, TextLink, useToast } from '../../components/ui';
import { rpc } from '../../lib/api';
import { purposes, subjects } from '../../lib/domain';
import type { ClassRoom, ImportReview } from '../../lib/domain';
import { MetadataFields, ReviewQuestions, reviewPayload, reviewRows } from './FileFields';
import type { ReviewRow } from './FileFields';
import { acceptSource } from './parser';
import { batchLimit, initialMetadata, metadata, readSources, stageSource } from './source';
import type { Metadata, Preview, UploadProgress } from './source';
import './batch.css';

type Entry = {
  preview: Preview; details: Metadata; error?: unknown; registered?: boolean;
  review?: { version: string; rows: ReviewRow[] }; approved?: number; edited?: boolean;
};

function entry(preview: Preview, rooms: ClassRoom[]): Entry {
  const details = initialMetadata(preview.file, rooms);
  details.topic = details.title.slice(0, 100);
  return { preview, details };
}
const readable = (item: Entry) => Boolean(item.preview.data?.items.length);
const editable = (item: Entry) => readable(item) && !item.registered;
const included = (item: Entry) => item.review?.rows.filter((row) => row.include).length ?? 0;
const issues = (item: Entry) => item.review
  ? item.review.rows.filter((row) => row.include && row.draft.issues.length).length
  : item.preview.data?.items.filter((row) => row.data.issues.length).length ?? 0;

function stateLabel(item: Entry) {
  if (item.approved !== undefined) return <Status tone="success">Đã duyệt</Status>;
  if (!readable(item)) return <Status tone="error">Không đọc được</Status>;
  if (item.error) return <Status tone="error">Cần xử lý</Status>;
  if (item.review) return <Status tone="info">{included(item) ? 'Chờ duyệt' : 'Bỏ qua'}</Status>;
  if (!item.details.classes.length) return <Status tone="warning">Chưa chọn lớp</Status>;
  if (!metadata.safeParse(item.details).success) return <Status tone="warning">Thiếu thông tin</Status>;
  return <Status tone="success">Sẵn sàng</Status>;
}

export function BatchImport({ previews, rooms, close }: {
  previews: Preview[]; rooms: ClassRoom[]; close: () => void;
}) {
  const [entries, setEntries] = useState(() => previews.map((p) => entry(p, rooms)));
  const [active, setActive] = useState(previews[0].key);
  const [copy, setCopy] = useState(false);
  const [leaving, setLeaving] = useState(false);
  const [confirm, setConfirm] = useState<Entry[]>([]);
  const [busy, setBusy] = useState('');
  const [processing, setProcessing] = useState('');
  const [addError, setAddError] = useState<unknown>(null);
  const [uploadingImage, setUploadingImage] = useState(false);
  const checkpoints = useRef(new Map<string, UploadProgress>());
  const input = useRef<HTMLInputElement>(null);
  const activeRow = useRef<HTMLDivElement>(null);
  const cache = useQueryClient();
  const toast = useToast();
  const current = entries.find((item) => item.preview.key === active)!;
  const { preview, details, review, approved } = current;
  const locked = Boolean(busy) || uploadingImage;
  const pending = entries.filter((item) => !item.review && readable(item));
  const ready = pending.filter((item) => metadata.safeParse(item.details).success);
  const waiting = entries.filter((item) => item.review && item.approved === undefined);
  const selected = waiting.filter(included);
  const completed = entries.filter((item) => item.approved !== undefined);
  const remaining = entries.filter((item) => item.preview.key !== active && editable(item));
  const dirty = pending.length > 0 || waiting.some((item) => item.edited);
  const finished = completed.length === entries.length;
  const needsClass = pending.length > 0 && pending.every((item) => !item.details.classes.length);
  const unreadable = entries.length - pending.length - waiting.length - completed.length;

  useEffect(() => {
    activeRow.current?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' });
  }, [active]);

  useEffect(() => {
    if (!dirty && !locked) return;
    function warn(event: BeforeUnloadEvent) { event.preventDefault(); event.returnValue = true; }
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [dirty, locked]);

  function focus(key: string) {
    setActive(key);
    window.scrollTo(0, 0);
  }
  function patch(key: string, changes: Partial<Entry>) {
    setEntries((items) => items.map((item) => item.preview.key === key ? { ...item, ...changes } : item));
  }
  async function add(files: File[]) {
    if (!files.length || locked) return;
    if (entries.length + files.length > batchLimit) {
      setAddError(new Error('Bạn có thể thêm tối đa ' + (batchLimit - entries.length) + ' tệp nữa.'));
      return;
    }
    setAddError(null);
    setBusy('Đang đọc tệp…');
    try {
      const extra = await readSources(files);
      setEntries((items) => [...items, ...extra.map((p) => entry(p, rooms))]);
      focus(extra[0].key);
    } finally { setBusy(''); }
  }

  function remove(item: Entry) {
    const rest = entries.filter((other) => other !== item);
    if (!rest.length) return close();
    if (item === current) focus(rest[0].preview.key);
    setEntries(rest);
    setAddError(null);
    checkpoints.current.delete(item.preview.key);
  }

  async function run(targets: Entry[], operation: 'stage' | 'approve') {
    if (locked || !targets.length) return;
    setConfirm([]);
    const stage = operation === 'stage';
    const failures: string[] = [];
    try {
      for (const [index, item] of targets.entries()) {
        const { key } = item.preview;
        setBusy((stage ? 'Đang lưu ' : 'Đang duyệt ') + (index + 1) + '/' + targets.length);
        setProcessing(key);
        const progress: UploadProgress = checkpoints.current.get(key) ?? {};
        checkpoints.current.set(key, progress);
        try {
          if (stage) {
            const details = metadata.parse(item.details);
            const version = await stageSource(item.preview, details, progress);
            const result = await rpc<ImportReview>('mint_review_file', { p_version: version });
            if (result.source.archived_at || !['review', 'approved'].includes(result.file.status)) throw new Error('Tệp chưa sẵn sàng duyệt.');
            patch(key, { details, registered: true, review: { version, rows: reviewRows(result.items) }, error: undefined,
              approved: result.file.status === 'approved' ? result.items.filter((row) => row.disposition === 'approved').length : undefined });
          } else if (item.review) {
            const count = await rpc<number>('mint_confirm_file', reviewPayload(item.review.version, item.review.rows));
            patch(key, { approved: count, error: undefined, edited: false });
          }
        } catch (error) {
          failures.push(key);
          patch(key, { error, registered: Boolean(progress.record || item.review) });
        }
      }
      const count = targets.length - failures.length;
      const next = stage ? targets.find((item) => !failures.includes(item.preview.key)) : waiting.find((item) => !targets.includes(item));
      focus((!stage && failures[0]) || next?.preview.key || targets[0].preview.key);
      const message = (stage ? 'Đã lưu ' : 'Đã duyệt ') + count + '/' + targets.length + ' tệp.';
      toast(message + (failures.length ? ' Chọn tệp cần xử lý để thử lại.' : ''), failures.length > 0);
    } finally {
      setProcessing('');
      setBusy('');
      void cache.invalidateQueries({ queryKey: ['files'] });
      if (!stage) {
        void cache.invalidateQueries({ queryKey: ['questions'] });
        for (const item of targets) void cache.invalidateQueries({ queryKey: ['file-review', item.review?.version] });
      }
    }
  }

  return <div className="page batch-page">
    <div className="batch-top">
      <Button variant="text" disabled={locked} onClick={() => dirty ? setLeaving(true) : close()}><ArrowLeft size={16} />Về kho đề</Button>
      {entries.length < batchLimit && <Button variant="secondary" disabled={locked} onClick={() => input.current?.click()}><Plus size={16} />Thêm tệp</Button>}
      <input className="visually-hidden" ref={input} aria-label="Thêm tệp vào danh sách" tabIndex={-1} type="file" multiple accept={acceptSource}
        onChange={(event) => { const files = Array.from(event.target.files ?? []); event.target.value = ''; void add(files); }} />
    </div>
    <PageHeading title={finished ? 'Đã duyệt ' + completed.length + ' tệp' : 'Nhập đề hàng loạt'} action={<div className="row-actions">
      {locked ? <Status tone="info"><LoaderCircle size={14} className="spin" /> {busy || 'Đang tải ảnh…'}</Status> : <>
        {pending.length > 0 && <Button disabled={!ready.length} variant={waiting.length ? 'secondary' : 'primary'}
          onClick={() => void run(ready, 'stage')}><Files size={17} />Lưu và duyệt{ready.length ? ' (' + ready.length + ')' : ''}</Button>}
        {waiting.length > 0 && <Button disabled={!selected.length} onClick={() => setConfirm(selected)}><Check size={17} />Lưu vào ngân hàng ({selected.length})</Button>}
        {finished && <Button onClick={close}><Check size={17} />Hoàn tất</Button>}
      </>}
    </div>}>
      <span aria-live="polite">{entries.length} tệp
        {needsClass ? ' · Chọn lớp cho từng đề hoặc áp dụng cùng một lớp cho nhiều đề.'
          : ' · ' + ready.length + ' sẵn sàng lưu · ' + waiting.length + ' chờ duyệt · ' + completed.length + ' đã duyệt'}
        {unreadable > 0 && ' · ' + unreadable + ' không đọc được'}</span>
    </PageHeading>
    <ErrorBox error={addError} />
    <div className="batch-layout">
      <section className="panel batch-list" aria-label="Danh sách đề">
        <h2>Danh sách đề <span>{entries.length}</span></h2>
        <div className="batch-scroll">
          {entries.map((item, index) => {
            const p = item.preview;
            const count = issues(item);
            return <div className="batch-row" key={p.key} data-active={active === p.key} ref={active === p.key ? activeRow : null}>
              <button type="button" disabled={locked} aria-pressed={active === p.key} onClick={() => focus(p.key)}>
                <span className="batch-index">{item.approved === undefined ? index + 1 : <Check size={15} />}</span>
                <span className="batch-summary">
                  <b>{item.details.title || p.file.name}</b>
                  <small>{p.data ? (item.approved ?? p.data.items.length) + ' câu' : p.file.name}
                    {count > 0 && item.approved === undefined && <span> · {count} cần kiểm tra</span>}</small>
                  {processing === p.key ? <Status tone="info">{busy}</Status> : stateLabel(item)}
                </span>
                {item.registered && <ChevronRight size={15} />}
              </button>
              {!item.registered && <IconButton label={'Bỏ ' + p.file.name} disabled={locked} onClick={() => remove(item)}><X size={15} /></IconButton>}
            </div>;
          })}
        </div>
      </section>
      <div key={active} className="stack batch-detail">
        <Panel title={review ? details.title : 'Thông tin đề'} icon={review ? ListChecks : FileText}
          description={preview.file.name + (preview.data ? ' · ' + preview.data.items.length + ' câu' : '')}
          action={stateLabel(current)}>
          <ErrorBox error={preview.error || current.error} />
          {preview.data?.warnings.map((warning) => <Notice key={warning}>{warning}</Notice>)}
          {!review && readable(current) && <>
            {current.registered && <Notice>Đã ghi nhận thông tin đề. Thử lại để tiếp tục tải tệp này.</Notice>}
            <fieldset className="stack" disabled={locked || current.registered}>
              <MetadataFields value={details} rooms={rooms} change={(details) => patch(active, { details, error: undefined })} validate />
            </fieldset>
            <div className="batch-actions">
              {remaining.length > 0 && <Button variant="text" disabled={locked || !details.classes.length} onClick={() => setCopy(true)}>
                <Copy size={16} />Áp dụng cho các tệp khác</Button>}
              <Button variant="secondary" disabled={locked || !ready.includes(current)} onClick={() => void run([current], 'stage')}>
                {current.error ? 'Thử lưu lại tệp này' : 'Lưu riêng tệp này'}</Button>
            </div>
          </>}
          {review && <p className="form-note">Khối {details.grade} · {subjects[details.subject]} · {purposes[details.purpose]} · {rooms.filter((room) => details.classes.includes(room.id)).map((room) => room.name).join(', ')}</p>}
          {approved !== undefined && review && <div className="batch-result">
            <BadgeCheck size={19} /><b>Đã lưu {approved} câu vào ngân hàng.</b>
            {!dirty && !locked && <TextLink to={'/teacher/question-bank?source=' + review.version}>Xem câu hỏi</TextLink>}
          </div>}
        </Panel>
        {!review && readable(current) && <Panel title="Câu hỏi đã đọc" description="Bạn có thể sửa câu hỏi và đáp án sau khi lưu tệp." icon={ListChecks}>
          <ol className="batch-prompts">{preview.data?.items.map(({ ordinal, data }) => <li key={ordinal}>
            <span>{ordinal}.</span><span>{data.prompt || 'Thiếu nội dung câu hỏi'}</span>
            {!!data.issues.length && <Status tone="warning">Cần kiểm tra</Status>}
          </li>)}</ol>
        </Panel>}
        {review && approved === undefined && <Panel title="Duyệt câu hỏi" icon={ListChecks}
          description={included(current) + ' / ' + review.rows.length + ' câu được chọn. Mở từng câu để sửa hoặc bỏ qua.'}
          action={<Button variant="secondary" disabled={locked || !included(current)} onClick={() => setConfirm([current])}>Duyệt riêng tệp này</Button>}>
          <fieldset disabled={locked}>
            <ReviewQuestions items={review.rows} version={review.version} onUploading={setUploadingImage}
              change={(rows) => patch(active, { review: { ...review, rows }, edited: true, error: undefined })} />
          </fieldset>
        </Panel>}
      </div>
    </div>
    {copy && <Confirm title="Áp dụng phân loại cho tệp khác" confirmLabel={'Áp dụng cho ' + remaining.length + ' tệp'} onClose={() => setCopy(false)}
      onConfirm={() => {
        setEntries(entries.map((item) => remaining.includes(item) ? { ...item, error: undefined, details: {
          ...details, title: item.details.title, topic: item.details.topic, classes: [...details.classes],
        } } : item));
        setCopy(false);
      }}>
      Dùng khối, môn, loại đề, độ khó mặc định và phạm vi lớp của “{details.title}” cho {remaining.length} tệp chưa lưu còn lại.
      Mỗi tệp giữ nguyên tên đề và chủ đề riêng.
    </Confirm>}
    {confirm.length > 0 && <ApprovalDialog targets={confirm} cancel={() => setConfirm([])} approve={(items) => void run(items, 'approve')} />}
    {leaving && <Confirm title="Rời danh sách đề?" onClose={() => setLeaving(false)} onConfirm={close} confirmLabel="Về kho đề" danger>
      Các tệp chưa lưu và chỉnh sửa chưa duyệt sẽ mất. Các tệp đã lưu vẫn có trong kho đề.
    </Confirm>}
  </div>;
}

function ApprovalDialog({ targets, cancel, approve }: { targets: Entry[]; cancel: () => void; approve: (items: Entry[]) => void }) {
  const [chosen, setChosen] = useState(targets);
  const count = chosen.reduce((total, item) => total + included(item), 0);
  return <Dialog title="Xác nhận duyệt đề" close={cancel}>
    <p className="form-note">Chọn tệp để lưu vào ngân hàng câu hỏi. Tệp bỏ chọn vẫn chờ duyệt. Học sinh chỉ thấy bài khi bạn công bố.</p>
    {targets.map((item) => <label className="batch-confirm" key={item.preview.key}>
      <input type="checkbox" checked={chosen.includes(item)} onChange={(event) => setChosen(event.target.checked
        ? [...chosen, item] : chosen.filter((other) => other !== item))} />
      <span><b>{item.details.title}</b><small>{item.preview.file.name} · {included(item)} câu</small></span>
      {issues(item) > 0 && <Status tone="warning">{issues(item)} cần kiểm tra</Status>}
    </label>)}
    <div className="form-actions">
      <Button variant="secondary" onClick={cancel}>Quay lại</Button>
      <Button disabled={!chosen.length} onClick={() => approve(chosen)}>Xác nhận {chosen.length} tệp · {count} câu</Button>
    </div>
  </Dialog>;
}
