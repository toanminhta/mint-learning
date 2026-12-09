import { useState } from 'react';
import { Bell, CheckCheck, LogOut, Mail, Send, ShieldCheck } from 'lucide-react';
import { Link } from 'react-router-dom';
import { Button, Dialog, Empty, ErrorBox, Field, Loading, PageHeading, Panel, Status, TextLink, useToast } from '../components/ui';
import { signOut, useSession } from '../features/authentication/session';
import { SupportHistory } from '../features/support/Support';
import { useData, useRpcAction } from '../lib/api';
import { date } from '../lib/domain';
import type { ClassRoom, Notification } from '../lib/domain';

export function NotificationsPage({ teacher }: { teacher: boolean }) {
  const data = useData<Notification[]>(['notifications'], 'mint_notifications', {}, true, { refetchInterval: 30_000, refetchOnMount: 'always' });
  const rooms = useData<ClassRoom[]>(['classes'], 'mint_classes', {}, teacher);
  const read = useRpcAction('mint_read_notification', [['notifications']]);
  const announce = useRpcAction('mint_class_announcement', [['notifications']]);
  const [compose, setCompose] = useState(false);
  const toast = useToast();
  return <div className="page"><PageHeading title="Thông báo" action={teacher && <Button onClick={() => { announce.reset(); setCompose(true); }}>
    <Send size={17} />Gửi thông báo lớp</Button>}>Theo dõi hoạt động, kết quả và trạng thái gửi.</PageHeading>
    <Panel title="Thông báo trong ứng dụng" icon={Bell} action={data.data?.some((item) => !item.read_at) && <Button variant="text"
      disabled={read.isPending} onClick={() => read.mutate({})}><CheckCheck size={18} />Đánh dấu tất cả đã đọc</Button>}>
      <ErrorBox error={data.error ?? read.error} retry={data.error ? () => void data.refetch() : undefined} />
      {data.isPending && <Loading />}
      {data.data?.length === 0 && <Empty title="Chưa có thông báo" icon={Bell} />}
      {data.data?.map((item) => <div className="list-row notification-row" key={item.id}>
        <div><strong>{item.title}</strong><small>{date(item.created_at)}</small>{item.body && <p>{item.body}</p>}</div>
        {!item.read_at && <Status tone="info">Chưa đọc</Status>}
        <div className="row-actions">{item.link && <Link to={item.link} className="button button-text" onClick={() => {
          if (!item.read_at) read.mutate({ p_id: item.id });
        }}>Mở nội dung</Link>}
          {!item.read_at && <Button variant="secondary" disabled={read.isPending} onClick={() => read.mutate({ p_id: item.id })}>Đã đọc</Button>}</div>
      </div>)}
    </Panel>
    {teacher && <SupportHistory teacher />}
    {compose && <Dialog title="Gửi thông báo cho lớp" close={() => { if (!announce.isPending) setCompose(false); }}>
      <form className="stack" onSubmit={(event) => {
        event.preventDefault();
        const form = new FormData(event.currentTarget);
        announce.mutate({ p_class: form.get('class'), p_title: form.get('title'), p_body: form.get('body') },
          { onSuccess: () => { setCompose(false); toast('Đã gửi thông báo cho lớp.'); } });
      }}>
        <Field label="Lớp nhận thông báo"><select name="class" required>
          <option value="">Chọn lớp</option>{rooms.data?.filter((room) => !room.archived_at).map((room) => <option key={room.id} value={room.id}>{room.name}</option>)}
        </select></Field>
        <Field label="Tiêu đề"><input name="title" required maxLength={120} /></Field>
        <Field label="Nội dung"><textarea name="body" required maxLength={2000} rows={4} /></Field>
        <ErrorBox error={rooms.error ?? announce.error} /><div className="form-actions"><Button type="submit" disabled={announce.isPending}>Gửi thông báo</Button></div>
      </form>
    </Dialog>}
  </div>;
}
export function SettingsPage({ teacher }: { teacher: boolean }) {
  const { account } = useSession();
  const [error, setError] = useState<unknown>(null);
  return <div className="page"><PageHeading title={teacher ? 'Cài đặt' : 'Tài khoản'}>Thông tin tài khoản và quyền riêng tư.</PageHeading>
    <Panel title="Thông tin đăng nhập" icon={ShieldCheck}>
      <dl className="details-grid"><div><dt>Họ tên</dt><dd>{account?.full_name || '—'}</dd></div>
        <div><dt>Gmail đã xác thực</dt><dd><Mail size={16} />{account?.email}</dd></div>
        <div><dt>Vai trò</dt><dd>{teacher ? 'Giáo viên' : 'Học sinh'}</dd></div>
        {account?.class_name && <div><dt>Lớp</dt><dd>{account.class_name}</dd></div>}</dl>
      <div className="row-actions"><TextLink to="/privacy">Xem quyền riêng tư</TextLink>
        <Button variant="secondary" onClick={() => { void signOut().catch(setError); }}><LogOut size={17} />Đăng xuất</Button></div>
      <ErrorBox error={error} />
    </Panel>
  </div>;
}
