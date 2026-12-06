import { describe, expect, it } from 'vitest';
import { decodeAnswer, parseFile, parseText } from '../../src/features/file-import/parser';

describe('trích xuất câu hỏi có nguồn', () => {
  it('giữ nguyên số mục nguồn, nhận đáp án và đánh dấu mục thiếu', () => {
    const result = parseText('Câu 1. Nội dung kiểm thử\nA. A\nB. B\nC. C\nD. D\nCâu 2. Chỉ có lời dẫn\nĐÁP ÁN\n1. B');
    expect(result).toHaveLength(2);
    expect(result[0].data).toMatchObject({ kind: 'single', answer: '1', options: ['A', 'B', 'C', 'D'] });
    expect(result[1].data.answer).toBeNull();
    expect(result[1].data.issues.join(' ')).toContain('Chưa tìm thấy đáp án');
  });

  it('cảnh báo công thức hỏng và giữ công thức có cặp dấu hợp lệ', () => {
    const result = parseText('Câu 1. Dạng công thức $x^2$\nĐáp án: có\nCâu 2. Biểu thức $y\nĐáp án: chưa rõ');
    expect(result[0].data.issues.join(' ')).not.toContain('công thức');
    expect(result[1].data.issues.join(' ')).toContain('công thức');
  });

  it('đọc danh sách đáp án, mệnh đề và cột ghép theo thứ tự', () => {
    expect(decodeAnswer('multi', 'A | D')).toEqual(['0', '3']);
    expect(decodeAnswer('statements', 'Đúng | Sai | Đ')).toEqual(['true', 'false', 'true']);
    expect(decodeAnswer('match', 'B | A')).toEqual(['1', '0']);
    expect(decodeAnswer('number', '1,25')).toBe('1,25');
  });

  it('phát hiện câu trùng và từ chối tệp không hợp lệ', async () => {
    const file = new File(['Câu 2. Nội dung lặp\nĐáp án: x\nCâu 7. Nội dung lặp\nĐáp án: x'], 'kiem-thu.txt');
    const result = await parseFile(file);
    expect(result.items.map((item) => item.source)).toEqual(['Câu 2 · Mục 1', 'Câu 7 · Mục 2']);
    expect(result.items.every((item) => item.data.issues.some((text) => text.includes('Trùng nội dung')))).toBe(true);
    await expect(parseFile(new File(['bad'], 'kiem-thu.docx'))).rejects.toThrow('đúng định dạng');
    await expect(parseFile(new File(['bad'], 'kiem-thu.exe'))).rejects.toThrow('DOCX');
  });
});
