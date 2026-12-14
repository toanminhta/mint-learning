import { useState } from 'react';
import { ImagePlus, X } from 'lucide-react';
import { Button, ErrorBox, Field, IconButton } from '../../components/ui';
import { cleanImage, LocalImage, MathText, PrivateImage } from '../../components/question-content';
import { upload } from '../../lib/api';
import { difficulties, questionKinds } from '../../lib/domain';
import type { Difficulty, Kind, QuestionData } from '../../lib/domain';
import { decodeAnswer, encodeAnswer } from './parser';

export function QuestionFields({ value, change, versionId, images, onUploading }: {
  value: QuestionData; change: (value: QuestionData) => void; versionId?: string; images?: Map<string, Blob>;
  onUploading?: (busy: boolean) => void;
}) {
  const [error, setError] = useState<unknown>(null);
  const [uploading, setUploading] = useState(false);
  const [answerText, setAnswerText] = useState(() => encodeAnswer(value.kind, value.answer));
  const hasOptions = ['single', 'multi', 'match', 'statements'].includes(value.kind);
  const essay = ['essay', 'essay_image'].includes(value.kind);
  const update = (part: Partial<QuestionData>) => change({ ...value, ...part });
  return <div className="question-fields stack">
    {value.issues.length > 0 && <ul className="review-issues">{value.issues.map((issue, index) => <li key={index}>{issue}</li>)}</ul>}
    <Field label="Nội dung câu hỏi" hint="Có thể dùng $…$ hoặc \(…\) cho công thức.">
      <textarea value={value.prompt} onChange={(event) => update({ prompt: event.target.value })} rows={4} maxLength={10_000} />
    </Field>
    {value.prompt.includes('$') || value.prompt.includes('\\(') || value.prompt.includes('\\[') ? <div className="math-preview"><MathText value={value.prompt} /></div> : null}
    <div className="form-grid three">
      <Field label="Dạng câu"><select value={value.kind} onChange={(event) => {
        setAnswerText(''); update({ kind: event.target.value as Kind, answer: null });
      }}>{Object.entries(questionKinds).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
      <Field label="Độ khó"><select value={value.difficulty} onChange={(event) => update({ difficulty: event.target.value as Difficulty })}>
        {Object.entries(difficulties).map(([key, name]) => <option key={key} value={key}>{name}</option>)}</select></Field>
      <Field label="Điểm"><input type="number" min=".01" max="1000" step=".01" value={value.points || ''} onChange={(event) => update({ points: Number(event.target.value) })} /></Field>
    </div>
    {hasOptions && <Field label={value.kind === 'match' ? 'Cột trái' : value.kind === 'statements' ? 'Các mệnh đề' : 'Các phương án'} hint="Mỗi mục trên một dòng. Giữ nguyên thứ tự khi khai báo đáp án.">
      <textarea rows={4} value={value.options.join('\n')} onChange={(event) => update({ options: event.target.value ? event.target.value.split('\n') : [] })} />
    </Field>}
    {value.kind === 'match' && <Field label="Cột phải"><textarea rows={3} value={value.right.join('\n')} onChange={(event) => update({ right: event.target.value.split('\n') })} /></Field>}
    {!essay && <Field label="Đáp án" hint={value.kind === 'single' ? 'Nhập A, B, C hoặc D.' :
      value.kind === 'boolean' ? 'Nhập Đúng hoặc Sai.' : value.kind === 'number' ? 'Nhập giá trị số. Chọn đơn vị ở ô riêng.' :
      value.kind === 'statements' ? 'Nhập Đúng | Sai theo thứ tự mệnh đề.' :
      value.kind === 'match' ? 'Nhập ký tự cột phải theo thứ tự từng mục cột trái. Ví dụ B | A.' :
      value.kind === 'multi' ? 'Phân cách bằng dấu |. Ví dụ A | C.' : 'Phân cách các đáp án tương đương bằng dấu |.'}>
      <input value={answerText} onChange={(event) => {
        setAnswerText(event.target.value); update({ answer: decodeAnswer(value.kind, event.target.value) });
      }} maxLength={3000} />
    </Field>}
    {value.kind === 'number' && <div className="form-grid two">
      <Field label="Sai số cho phép"><input type="number" min="0" step="any" value={value.tolerance} onChange={(event) => update({ tolerance: Number(event.target.value) })} /></Field>
      <Field label="Đơn vị"><input maxLength={30} value={value.unit} onChange={(event) => update({ unit: event.target.value })} /></Field>
    </div>}
    <Field label="Lời giải (nếu có)"><textarea rows={2} value={value.explanation} onChange={(event) => update({ explanation: event.target.value })} maxLength={10_000} /></Field>
    {essay && <Field label="Tiêu chí chấm (nếu có)"><textarea rows={2} value={value.rubric} onChange={(event) => update({ rubric: event.target.value })} maxLength={4000} /></Field>}
    {value.assets.length > 0 && <div className="media-row">{value.assets.map((asset) => {
      const blob = images?.get(asset);
      return <div className="media-item" key={asset}>{blob ? <LocalImage blob={blob} /> : <PrivateImage path={asset} />}
        <IconButton label="Bỏ hình khỏi câu hỏi" onClick={() => update({ assets: value.assets.filter((path) => path !== asset) })}><X size={15} /></IconButton></div>;
    })}</div>}
    {versionId && value.assets.length < 4 && <label className="button button-secondary image-picker">
      <ImagePlus size={17} />{uploading ? 'Đang tải ảnh…' : 'Đính kèm hình minh họa'}
      <input type="file" accept="image/png,image/jpeg" aria-label="Đính kèm hình minh họa" disabled={uploading}
        onChange={(event) => {
          const file = event.target.files?.[0];
          event.target.value = '';
          if (!file) return;
          setError(null); setUploading(true); onUploading?.(true);
          void cleanImage(file).then(async ({ data, extension }) => {
            const path = versionId + '/' + crypto.randomUUID() + '.' + extension;
            await upload('mint-assets', path, data, data.type);
            update({ assets: [...value.assets, path] });
          }).catch(setError).finally(() => { setUploading(false); onUploading?.(false); });
        }} />
    </label>}
    <ErrorBox error={error} />
    {value.issues.length > 0 && versionId && <Button variant="text" onClick={() => update({ issues: [] })}>Đã đối chiếu các cảnh báo</Button>}
  </div>;
}
