import { createContext, useContext, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { ImagePlus, Mail, MessageSquareText, Send } from 'lucide-react';
import { Button, Dialog, Empty, ErrorBox, Field, Loading, PageHeading, Panel, Status, useToast } from '../../components/ui';
import { cleanImage } from '../../components/question-content';
import { useSession } from '../authentication/session';
import { sendSupport, useData } from '../../lib/api';
import type { SupportContext, SupportRecord } from '../../lib/domain';
import { date } from '../../lib/domain';

type Context = SupportContext & { question_id: string };
const Launcher = createContext<(context?: Context) => void>(() => {});
export function useAskTeacher() { return useContext(Launcher); }

export function SupportProvider({ children }: { children: ReactNode }) {
  const [open, setOpen] = useState<{ context?: Context } | null>(null);
  return <Launcher.Provider value={(context) => setOpen({ context })}>
    {children}
    {!open && <button className="support-launcher" type="button" onClick={() => setOpen({})}><MessageSquareText size={21} />Hỏi giáo viên</button>}
    {open && <SupportForm context={open.context} close={() => setOpen(null)} />}
  </Launcher.Provider>;
}

function SupportForm({ context, close }: { context?: Context; close: () => void }) {
  const { account } = useSession();
  const cache = useQueryClient();
  const toast = useToast();
  const [subject, setSubject] = useState(context ? 'Thắc mắc về câu ' + context.position : '');
  const [message, setMessage] = useState('');
  const [image, setImage] = useState<File | null>(null);
  const [imageLabel, setImageLabel] = useState('');
  const [error, setError] = useState<unknown>(null);
  const [processing, setProcessing] = useState(false);
  const request = useRef<{ key: string; subject: string; message: string; image: File | null } | null>(null);
  const send = useMutation({
    mutationFn: () => {
      if (subject.trim().length < 1 || message.trim().length < 5) throw new Error('Nhập tiêu đề và nội dung từ 5 ký tự.');
      const previous = request.current;
      if (!previous || previous.subject !== subject.trim() || previous.message !== message.trim() || previous.image !== image) {
        request.current = { key: crypto.randomUUID(), subject: subject.trim(), message: message.trim(), image };
      }
      const form = new FormData();
      const value = request.current!;
      form.set('request_key', value.key); form.set('subject', value.subject); form.set('message', value.message);
      if (value.image) form.set('image', value.image);
      if (context) form.set('question_id', context.question_id);
      return sendSupport(form);
    },
    onSuccess: ({ status }) => {
      void cache.invalidateQueries({ queryKey: ['support'] });
      toast(status === 'sent' ? 'Nhà cung cấp email đã tiếp nhận câu hỏi.' :
        status === 'failed' ? 'Yêu cầu đã lưu. Lần gửi email này thất bại.' :
          'Đã tiếp nhận thắc mắc. Bạn có thể theo dõi trạng thái gửi.');
      close();
    },
  });
  if (!account) return null;
  return <Dialog title="Gửi câu hỏi cho giáo viên" close={() => { if (!send.isPending) close(); }}>
    <form className="stack" onSubmit={(event) => { event.preventDefault(); setError(null); send.mutate(); }}>
      <div className="support-profile"><Mail size={20} /><div><strong>{account.full_name} · {account.class_name}</strong><small>{account.email}</small></div>
        <Status tone="success">Đã xác thực</Status></div>
      {context && <div className="context-note">{context.title} · Câu {context.position}</div>}
      <Field label="Tiêu đề"><input required disabled={send.isPending} maxLength={150} value={subject} onChange={(event) => setSubject(event.target.value)} placeholder="Bạn cần hỏi về điều gì?" /></Field>
      <Field label="Nội dung" hint={message.length + '/5.000 ký tự'}><textarea required disabled={send.isPending} minLength={5} maxLength={5000} rows={5}
        placeholder="Viết câu hỏi của bạn…" value={message} onChange={(event) => setMessage(event.target.value)} /></Field>
      <div className="row-actions"><label className="button button-secondary image-picker"><ImagePlus size={17} />
        {processing ? 'Đang đọc ảnh…' : image ? imageLabel : 'Đính kèm ảnh'}
        <input type="file" aria-label="Đính kèm ảnh thắc mắc" accept="image/png,image/jpeg" disabled={processing || send.isPending} onChange={(event) => {
          const file = event.target.files?.[0]; event.target.value = '';
          if (!file) return;
          setProcessing(true); setError(null);
          void cleanImage(file).then(({ data, extension }) => {
            setImage(new File([data], 'anh-thac-mac.' + extension, { type: data.type })); setImageLabel(file.name);
          }).catch(setError).finally(() => setProcessing(false));
        }} />
      </label>{image && <Button variant="text" disabled={send.isPending} onClick={() => setImage(null)}>Bỏ ảnh</Button>}</div>
      <p className="form-note">MinT gửi nội dung, Gmail và ảnh bạn chọn đến giáo viên phụ trách. Phản hồi sẽ về Gmail của bạn.</p>
      <ErrorBox error={error ?? send.error} />
      <div className="form-actions"><Button variant="secondary" onClick={close} disabled={send.isPending}>Hủy</Button>
        <Button type="submit" disabled={processing || send.isPending}><Send size={17} />{send.isPending ? 'Đang tiếp nhận…' : 'Gửi câu hỏi'}</Button></div>
    </form>
  </Dialog>;
}
const statuses = {
  uploading: { label: 'Đang tải ảnh', tone: 'info' }, queued: { label: 'Đang xử lý', tone: 'info' }, processing: { label: 'Đang gửi', tone: 'info' },
  sent: { label: 'Đã gửi', tone: 'success' }, failed: { label: 'Gửi thất bại', tone: 'error' },
} as const;
export function SupportHistory({ teacher = false }: { teacher?: boolean }) {
  const data = useData<SupportRecord[]>(['support'], 'mint_support_history', {}, true, 15_000);
  return <Panel title={teacher ? 'Thắc mắc đã tiếp nhận' : 'Câu hỏi đã gửi'} icon={MessageSquareText}>
    <ErrorBox error={data.error} retry={() => void data.refetch()} />{data.isPending && <Loading />}
    {data.data?.length === 0 && <Empty icon={Mail} title={teacher ? 'Chưa có thắc mắc' : 'Bạn chưa gửi câu hỏi nào'} />}
    {data.data?.map((item) => <details className="question-disclosure" key={item.id}>
      <summary><span>{item.subject}</span>
        <span className="question-preview-text">{teacher ? item.student_name + ' · ' + item.class_name + ' · ' : ''}{date(item.created_at)}</span>
        <Status tone={statuses[item.status].tone}>{statuses[item.status].label}</Status>
      </summary>
      <div className="support-message">{item.context && <small>{item.context.title} · Câu {item.context.position}</small>}
        <p>{item.message}</p>{item.attachment && <small>Có ảnh đính kèm khi gửi.</small>}</div>
    </details>)}
  </Panel>;
}
export function StudentSupport() {
  const open = useAskTeacher();
  return <div className="page">
    <PageHeading title="Hỏi giáo viên" action={<Button onClick={() => open()}><MessageSquareText size={18} />Gửi câu hỏi mới</Button>}>
      Gửi thắc mắc cho giáo viên phụ trách lớp và nhận phản hồi qua Gmail.
    </PageHeading>
    <SupportHistory />
  </div>;
}
