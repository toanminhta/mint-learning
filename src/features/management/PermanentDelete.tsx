import { useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Button, Confirm, ErrorBox, useToast } from '../../components/ui';
import { client, rpc, useData } from '../../lib/api';

type Kind = 'student' | 'teacher' | 'class' | 'activity' | 'file';
type ObjectPath = { bucket: string; path: string };

const effects: Record<Kind, string> = {
  student: 'Tài khoản đăng nhập, bài nộp, điểm và thắc mắc của học sinh sẽ bị xóa.',
  teacher: 'Tài khoản đăng nhập sẽ bị xóa. Nếu giáo viên còn lớp, bài, tệp hoặc dữ liệu chấm điểm, hệ thống sẽ yêu cầu xử lý dữ liệu liên quan trước.',
  class: 'Mã tham gia, danh sách thành viên, yêu cầu tham gia, bài nộp, điểm và thắc mắc của lớp sẽ bị xóa. Các tài khoản học sinh, bài và tệp nguồn vẫn được giữ.',
  activity: 'Bài, mọi lượt làm và điểm của bài sẽ bị xóa. Các tệp nguồn và câu hỏi vẫn được giữ.',
  file: 'Tệp gốc, hình minh họa, mọi phiên bản và câu hỏi của tệp sẽ bị xóa. Nếu tệp đang được dùng trong bài hoặc lượt làm, hệ thống sẽ yêu cầu xử lý liên kết trước.',
};

async function cleanStorage() {
  const objects = await rpc<ObjectPath[]>('mint_purge_pending');
  const pathsByBucket = new Map<string, string[]>();
  for (const { bucket, path } of objects) {
    const paths = pathsByBucket.get(bucket) ?? [];
    paths.push(path);
    pathsByBucket.set(bucket, paths);
  }
  for (const [bucket, paths] of pathsByBucket) {
    for (let index = 0; index < paths.length; index += 100) {
      const { error } = await client().storage.from(bucket).remove(paths.slice(index, index + 100));
      if (error) throw new Error('Kho lưu trữ chưa xóa xong. Hãy thử lại.');
    }
  }
  if ((await rpc<ObjectPath[]>('mint_purge_pending')).length) {
    throw new Error('Kho lưu trữ còn tệp chờ xóa. Hãy thử lại.');
  }
}

export function StorageCleanup() {
  const pending = useData<ObjectPath[]>(['purge-pending'], 'mint_purge_pending');
  const action = useMutation({ mutationFn: cleanStorage, onSettled: () => pending.refetch() });
  if (!pending.data?.length && !action.error) return null;
  return <div className="row-actions">
    <Button variant="secondary" disabled={action.isPending} onClick={() => action.mutate()}>
      Dọn tệp chờ xóa
    </Button>
    <ErrorBox error={action.error} />
  </div>;
}

export function PermanentDelete({ kind, id, label }: { kind: Kind; id: string; label: string }) {
  const [open, setOpen] = useState(false);
  const cache = useQueryClient();
  const toast = useToast();
  const action = useMutation({
    mutationFn: async () => {
      const args = { p_kind: kind, p_id: id };
      const deleted = await rpc<boolean>('mint_purge', args);
      try {
        await cleanStorage();
      } catch (error) {
        if (!deleted) throw error;
        return false;
      }
      if (!deleted && !await rpc<boolean>('mint_purge', args)) {
        throw new Error('Tài khoản đã khóa trong lúc dọn tệp. Hãy thử xóa lại.');
      }
      return true;
    },
    onSuccess: (complete) => {
      setOpen(false);
      toast(complete ? 'Đã xóa vĩnh viễn.' : 'Đã xóa dữ liệu. Còn tệp chờ dọn trong kho lưu trữ.', !complete);
    },
    onSettled: () => cache.invalidateQueries(),
  });
  return <>
    <Button variant="text" onClick={() => { action.reset(); setOpen(true); }} aria-label={'Xóa vĩnh viễn ' + label}>
      Xóa vĩnh viễn
    </Button>
    {open && <Confirm title={'Xóa vĩnh viễn “' + label + '”'} danger confirmLabel="Xóa vĩnh viễn"
      pending={action.isPending} error={action.error} onClose={() => setOpen(false)} onConfirm={() => action.mutate()}>
      {effects[kind]} Thao tác này không thể hoàn tác.
    </Confirm>}
  </>;
}
