import { useState } from 'react';
import { ChevronDown } from 'lucide-react';
import { Link } from 'react-router-dom';
import { Field, Notice, Status } from '../../components/ui';
import { difficulties, grades, purposes, subjects } from '../../lib/domain';
import type { ClassRoom, ImportItem } from '../../lib/domain';
import { QuestionFields } from './QuestionFields';
import { metadata } from './source';
import type { Metadata } from './source';

export function MetadataFields({ value, rooms, change, validate }: {
  value: Metadata; rooms: ClassRoom[]; change: (next: Metadata) => void; validate: boolean;
}) {
  const errors = validate ? metadata.safeParse(value).error?.issues : undefined;
  const hint = (key: keyof Metadata) => errors?.find((issue) => issue.path[0] === key)?.message;
  const available = rooms.filter((room) => String(room.grade) === value.grade);
  return <>
    {!rooms.length && <Notice>Tạo lớp trước khi lưu tệp. <Link to="/teacher/classes">Mở quản lý lớp</Link></Notice>}
    <Field label="Tên đề" hint={hint('title')}><input value={value.title} maxLength={140}
      onChange={(event) => change({ ...value, title: event.target.value })} /></Field>
    <div className="form-grid two">
      <Field label="Khối"><select value={value.grade} onChange={(event) => change({ ...value, grade: event.target.value as Metadata['grade'], classes: [] })}>
        {grades.map((grade) => <option value={grade} key={grade}>Khối {grade}</option>)}</select></Field>
      <Field label="Môn học"><select value={value.subject} onChange={(event) => change({ ...value, subject: event.target.value as Metadata['subject'] })}>
        {Object.entries(subjects).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
    </div>
    <Field label="Chủ đề" hint={hint('topic')}><input placeholder="Nhập chủ đề của tài liệu" value={value.topic} maxLength={100}
      onChange={(event) => change({ ...value, topic: event.target.value })} /></Field>
    <div className="form-grid two">
      <Field label="Loại đề"><select value={value.purpose} onChange={(event) => change({ ...value, purpose: event.target.value as Metadata['purpose'] })}>
        {Object.entries(purposes).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
      <Field label="Độ khó mặc định"><select value={value.difficulty} onChange={(event) => change({ ...value, difficulty: event.target.value as Metadata['difficulty'] })}>
        {Object.entries(difficulties).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
    </div>
    <fieldset className="fieldset"><legend>Phạm vi lớp được sử dụng</legend><div className="check-grid">
      {available.map((room) => <label className="check-option" key={room.id}>
        <input type="checkbox" checked={value.classes.includes(room.id)} onChange={(event) => change({ ...value,
          classes: event.target.checked ? [...value.classes, room.id] : value.classes.filter((id) => id !== room.id),
        })} />{room.name}</label>)}
      {!available.length && <small>Chưa có lớp trong khối này.</small>}
    </div>{hint('classes') && <small className="form-error">{hint('classes')}</small>}</fieldset>
  </>;
}

export type ReviewRow = ImportItem & { include: boolean };
export function reviewRows(items: ImportItem[]): ReviewRow[] {
  return items.map((item) => ({ ...item, include: item.disposition !== 'skipped' }));
}
export function reviewPayload(version: string, items: ReviewRow[]) {
  return { p_version: version, p_review: items.map(({ id, include, draft }) => ({ id, include, data: draft })) };
}

export function ReviewQuestions({ items, version, change, onUploading }: {
  items: ReviewRow[]; version: string; change: (items: ReviewRow[]) => void; onUploading: (busy: boolean) => void;
}) {
  // Avoid rendering hundreds of editors and fetching their images before they are opened.
  const [opened, setOpened] = useState<ReadonlySet<string>>(new Set());
  return <>{items.map((item) => {
    const update = (part: Partial<ReviewRow>) => change(items.map((row) => row.id === item.id ? { ...row, ...part } : row));
    return <details className="question-disclosure" key={item.id} onToggle={(event) => {
      if (event.currentTarget.open && !opened.has(item.id)) setOpened((old) => new Set(old).add(item.id));
    }}>
      <summary><span>{item.source_label}</span><span className="question-preview-text">{item.draft.prompt || 'Nội dung cần kiểm tra'}</span>
        <Status tone={!item.include ? 'neutral' : item.draft.issues.length ? 'warning' : 'info'}>{!item.include ? 'Bỏ qua' : item.draft.issues.length ? 'Cần kiểm tra' : 'Được chọn'}</Status><ChevronDown size={16} /></summary>
      {opened.has(item.id) && <>
        <label className="check-option review-include"><input type="checkbox" checked={item.include}
          onChange={(event) => update({ include: event.target.checked })} />Lưu câu này</label>
        <QuestionFields value={item.draft} change={(draft) => update({ draft })} versionId={version} onUploading={onUploading} />
      </>}
    </details>;
  })}</>;
}
