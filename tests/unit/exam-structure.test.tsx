// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/react';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { MemoryRouter } from 'react-router-dom';
import { expect, it, vi } from 'vitest';
import { TeacherActivities } from '../../src/pages/teacher/Activities';

const save = vi.hoisted(() => vi.fn());
const classroom = { id: 'class-7a1', grade: 7, name: '7A1', archived_at: null };
const sources = [
  { chapter: 16, purpose: 'exam' },
  { chapter: 10, purpose: 'practice' },
  { chapter: 5, purpose: 'bank' },
].map(({ chapter, purpose }) => ({
  id: 'source-' + chapter,
  grade: 7,
  title: 'Bài ' + chapter,
  purpose,
  archived_at: null,
  classes: [{ id: classroom.id, name: classroom.name }],
  versions: [{
    id: 'version-' + chapter, version: 1, original_name: 'bai-' + chapter + '.docx',
    status: 'approved', question_counts: { single: 10, statements: 4, text: 6, essay: 4 },
  }],
}));
vi.mock('../../src/lib/api', () => ({
  useData: (_key: unknown, rpc: string) => ({
    data: rpc === 'mint_files' ? sources : rpc === 'mint_classes' ? [classroom] : [],
    isSuccess: true, isPending: false, error: null,
  }),
  useRpcAction: (rpc: string) => ({
    mutate: rpc === 'mint_save_activity' ? save : vi.fn(), reset: vi.fn(), isPending: false, error: null,
  }),
  errMessage: (error: Error) => error.message,
}));

it('saves each section quota with the selected file version', () => {
  Object.defineProperties(HTMLDialogElement.prototype, {
    showModal: { configurable: true, value(this: HTMLDialogElement) { this.open = true; } },
    close: { configurable: true, value(this: HTMLDialogElement) { this.open = false; } },
  });
  const view = render(<QueryClientProvider client={new QueryClient()}><MemoryRouter><TeacherActivities kind="exam" /></MemoryRouter></QueryClientProvider>);
  try {
    fireEvent.click(screen.getByRole('button', { name: 'Tạo bài mới' }));
    const dialog = within(screen.getByRole('dialog', { name: 'Tạo bài kiểm tra' }));
    fireEvent.change(dialog.getByLabelText('Tên bài'), { target: { value: 'Đề cuối kỳ' } });
    fireEvent.click(dialog.getByRole('checkbox', { name: classroom.name }));
    fireEvent.change(dialog.getByLabelText('Cách tạo đề'), { target: { value: 'exam_by_file' } });
    fireEvent.change(dialog.getByLabelText('Đóng bài'), { target: { value: '2027-06-01T10:00' } });
    fireEvent.change(dialog.getByLabelText('Thời lượng (phút)'), { target: { value: '45' } });

    function addRow(section: RegExp, file: number, count: number, kind?: string) {
      const group = within(dialog.getByRole('group', { name: section }));
      fireEvent.click(group.getByRole('button', { name: /^Thêm tệp cho/ }));
      const files = group.getAllByLabelText('Tệp đề');
      fireEvent.change(files[files.length - 1], { target: { value: 'version-' + file } });
      const counts = group.getAllByLabelText('Số câu');
      fireEvent.change(counts[counts.length - 1], { target: { value: String(count) } });
      if (kind) {
        const kinds = group.getAllByLabelText('Dạng câu');
        fireEvent.change(kinds[kinds.length - 1], { target: { value: kind } });
      }
    }
    addRow(/^Trắc nghiệm một đáp án/, 16, 2);
    const firstSource = within(dialog.getByRole('group', { name: /^Trắc nghiệm một đáp án/ })).getByLabelText('Tệp đề');
    expect(within(firstSource).getByRole('option', { name: /Bài 10 .* Bài tập tự luyện/ })).toBeTruthy();
    expect(within(firstSource).getByRole('option', { name: /Bài 5 .* Ngân hàng chưa công bố/ })).toBeTruthy();
    addRow(/^Trắc nghiệm một đáp án/, 10, 8);
    addRow(/^Trắc nghiệm một đáp án/, 5, 2);
    addRow(/^Đúng \/ Sai/, 5, 4);
    addRow(/^Trả lời ngắn và tự luận/, 16, 4);
    addRow(/^Trả lời ngắn và tự luận/, 16, 2, 'essay');

    expect(dialog.getByText('Tổng 22/100 câu')).toBeTruthy();
    expect(dialog.getByText('Có 6 câu phù hợp.')).toBeTruthy();
    fireEvent.click(dialog.getByRole('button', { name: 'Lưu bản nháp' }));
    expect(save).toHaveBeenCalledOnce();
    expect(save.mock.calls[0][0]).toMatchObject({
      p_classes: [classroom.id], p_sources: ['version-16', 'version-10', 'version-5'],
      p_config: {
        mode: 'exam_by_file', item_count: 0, allowed_kinds: [],
        recipe: [
          { section: 'multiple_choice', file_version_id: 'version-16', count: 2 },
          { section: 'multiple_choice', file_version_id: 'version-10', count: 8 },
          { section: 'multiple_choice', file_version_id: 'version-5', count: 2 },
          { section: 'true_false', file_version_id: 'version-5', kind: 'statements', count: 4 },
          { section: 'written', file_version_id: 'version-16', kind: 'text', count: 4 },
          { section: 'written', file_version_id: 'version-16', kind: 'essay', count: 2 },
        ],
      },
    });
  } finally {
    view.unmount();
  }
});
