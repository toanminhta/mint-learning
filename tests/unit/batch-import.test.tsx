// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import Imports from '../../src/pages/teacher/Imports';
import { parseText, type Extracted } from '../../src/features/file-import/parser';
import { initialMetadata, stageSource } from '../../src/features/file-import/source';
import type { UploadProgress } from '../../src/features/file-import/source';

const { rpc, upload } = vi.hoisted(() => ({ rpc: vi.fn(), upload: vi.fn() }));
vi.mock('../../src/features/authentication/session', () => ({
  useSession: () => ({ account: { role: 'teacher' }, configured: true }),
}));
vi.mock('../../src/lib/api', () => ({
  useData: (_key: unknown, name: string) => ({
    data: name === 'mint_classes' ? [{ id: '8a', name: '8A', grade: 8 }, { id: '7b', name: '7B', grade: 7 }] : [],
    isSuccess: true, isPending: false,
  }),
  useRpcAction: () => ({}), rpc, upload, errMessage: (e: Error) => e.message,
}));

function file(name: string, content: string) {
  return Object.assign(new File([content], name), { arrayBuffer: async () => new TextEncoder().encode(content).buffer });
}
const sample = (i: number) => file('Bài ' + i + '.txt', 'Câu 1. Đề ' + i + '\nDạng câu: Trả lời ngắn\nĐáp án: ' + i);
function open(files: File[]) {
  render(<QueryClientProvider client={new QueryClient()}><MemoryRouter><Imports /></MemoryRouter></QueryClientProvider>);
  fireEvent.change(screen.getByLabelText('Chọn tệp đề'), { target: { files } });
  return screen.findByText('Nhập đề hàng loạt');
}
function click(name: string) { fireEvent.click(screen.getByRole('button', { name })); }
function choose(i: number) { fireEvent.click(screen.getByRole('button', { name: new RegExp('^' + i + ' *Bài ' + i) })); }
function change(label: string, value: string) { fireEvent.change(screen.getByLabelText(label), { target: { value } }); }
function apply(count: number) {
  fireEvent.click(screen.getByLabelText('8A'));
  click('Áp dụng cho các tệp khác');
  click('Áp dụng cho ' + count + ' tệp');
}
const calls = (name: string) => rpc.mock.calls.filter(([method]) => method === name).map(([, args]) => args);

beforeEach(() => {
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
  Object.defineProperties(HTMLDialogElement.prototype, {
    showModal: { configurable: true, value(this: HTMLDialogElement) { this.open = true; } },
    close: { configurable: true, value(this: HTMLDialogElement) { this.open = false; } },
  });
  const staged = new Map<string, Extracted[]>();
  rpc.mockReset().mockImplementation(async (name, args) => {
    const id = args.p_version;
    if (name === 'mint_register_file') return { id: args.p_name, path: args.p_name };
    if (name === 'mint_stage_file') { staged.set(id, args.p_items); return; }
    if (name === 'mint_review_file') return {
      source: {}, file: { id, status: 'review' },
      items: staged.get(id)!.map((i) => ({ id: id + '-' + i.ordinal, draft: i.data, source_label: i.source })),
    };
    if (name === 'mint_confirm_file') {
      if (!args.p_review[0].data.answer) throw new Error('Thiếu đáp án');
      return 1;
    }
    throw new Error('Unexpected RPC ' + name);
  });
  upload.mockReset().mockResolvedValue(undefined);
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); });

it('keeps five names, scopes and edited answers independent, then confirms a subset', async () => {
  await open([1, 2, 3, 4, 5].map(sample));
  apply(4);
  choose(3);
  change('Tên đề', 'Bài 3 Hoá');
  change('Chủ đề', 'Mol');
  change('Loại đề', 'exam');
  change('Khối', '7');
  expect((screen.getByLabelText('7B') as HTMLInputElement).checked).toBe(false);
  expect(screen.getByText('Lưu và duyệt (4)')).toBeTruthy();
  fireEvent.click(screen.getByLabelText('7B'));
  click('Lưu và duyệt (5)');
  await screen.findByText('Lưu vào ngân hàng (5)');
  expect(calls('mint_register_file')).toHaveLength(5);
  expect(calls('mint_register_file')[2]).toMatchObject({ p_title: 'Bài 3 Hoá', p_classes: ['7b'], p_grade: 7, p_topic: 'Mol', p_purpose: 'exam' });
  expect(calls('mint_register_file')[3]).toMatchObject({ p_title: 'Bài 4', p_classes: ['8a'], p_topic: 'Bài 4', p_purpose: 'practice' });
  choose(3);
  fireEvent.click(screen.getByText('Đề 3'));
  fireEvent.change(await screen.findByLabelText('Đáp án'), { target: { value: 'mol' } });
  choose(4);
  click('Lưu vào ngân hàng (5)');
  const dialog = within(screen.getByRole('dialog'));
  fireEvent.click(dialog.getAllByRole('checkbox')[4]);
  click('Xác nhận 4 tệp · 4 câu');
  await screen.findByText('Lưu vào ngân hàng (1)');
  expect(calls('mint_confirm_file')).toHaveLength(4);
  expect(calls('mint_confirm_file')[2]).toMatchObject({ p_version: 'Bài 3.txt', p_review: [{ id: 'Bài 3.txt-1', data: { answer: ['mol'] } }] });
  expect(calls('mint_confirm_file')[3].p_review[0].data.answer).toEqual(['4']);
  click('Duyệt riêng tệp này');
  click('Xác nhận 1 tệp · 1 câu');
  await screen.findByText('Hoàn tất');
  expect(calls('mint_confirm_file')).toHaveLength(5);
});

it('isolates malformed files and retries only the interrupted upload, then a failed approval', async () => {
  await open([sample(1), file('hỏng.docx', 'broken'), file('trống.txt', 'empty'), sample(4)]);
  apply(1);
  upload.mockRejectedValueOnce(new Error('Mất kết nối'));
  click('Lưu và duyệt (2)');
  await screen.findByText('Lưu vào ngân hàng (1)');
  expect(calls('mint_register_file')).toHaveLength(2);
  expect(calls('mint_stage_file')[0].p_version).toBe('Bài 4.txt');
  choose(1);
  click('Thử lưu lại tệp này');
  await screen.findByText('Lưu vào ngân hàng (2)');
  expect(calls('mint_register_file')).toHaveLength(2);
  expect(upload).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByText('Đề 1'));
  fireEvent.change(await screen.findByLabelText('Đáp án'), { target: { value: '' } });
  click('Lưu vào ngân hàng (2)');
  click('Xác nhận 2 tệp · 2 câu');
  await screen.findByText('Thiếu đáp án');
  expect(calls('mint_confirm_file').map((args) => args.p_version)).toEqual(['Bài 1.txt', 'Bài 4.txt']);
  change('Đáp án', '1');
  click('Lưu vào ngân hàng (1)');
  click('Xác nhận 1 tệp · 1 câu');
  await screen.findByText('4 tệp · 0 sẵn sàng lưu · 0 chờ duyệt · 2 đã duyệt · 2 không đọc được');
  expect(calls('mint_confirm_file').map((args) => args.p_version)).toEqual(['Bài 1.txt', 'Bài 4.txt', 'Bài 1.txt']);
});

it('keeps image tokens local to each file and reuses successful uploads when staging is retried', async () => {
  const items = parseText('Câu 1. MINTINLINEIMAGE0 Hình\nDạng câu: Tự luận');
  const images = new Map([['MINTINLINEIMAGE0', new Blob(['image'], { type: 'image/png' })]]);
  for (const i of [1, 2]) {
    const file = sample(i);
    const preview = { key: String(i), file, data: { items, images, warnings: [] }, error: null };
    const progress: UploadProgress = {};
    const stage = () => stageSource(preview, { ...initialMetadata(file, []), topic: 'Hình', classes: ['8a'] }, progress);
    if (i === 1) {
      rpc.mockResolvedValueOnce({ id: file.name, path: file.name }).mockRejectedValueOnce(new Error('Lỗi lưu'));
      await expect(stage()).rejects.toThrow('Lỗi lưu');
    }
    await stage();
    await stage();
    expect(calls('mint_stage_file').at(-1).p_items[0].data.assets[0].startsWith(file.name + '/')).toBe(true);
  }
  expect(upload).toHaveBeenCalledTimes(4);
  expect(calls('mint_register_file')).toHaveLength(2);
  expect(calls('mint_stage_file')).toHaveLength(3);
  expect(calls('mint_stage_file')[0]).toEqual(calls('mint_stage_file')[1]);
});
