import { expect, test } from '@playwright/test';
import { docxFixture, excelFixture, pdfFixture } from './fixtures';

test.use({ colorScheme: 'light' });
test('empty database experience, hash routing, responsive layout and template downloads', async ({ page, request, isMobile }) => {
  await page.goto('/mint-learning/');
  await expect(page.getByRole('heading', { name: 'Kho đề tải lên', exact: true })).toBeVisible();
  await expect(page.getByText('Chưa có tệp đã lưu')).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1)).toBeTruthy();
  await page.getByRole('button', { name: 'Bật chế độ tối' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Kho đề tải lên', exact: true })).toBeVisible();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  if (isMobile) await page.getByRole('button', { name: 'Mở điều hướng' }).click();
  await page.getByRole('link', { name: 'Ngân hàng câu hỏi', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Cần kết nối Supabase' })).toBeVisible();
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Cần kết nối Supabase' })).toBeVisible();
  await page.goto('/mint-learning/#/student/dashboard');
  await expect(page.getByRole('heading', { name: 'Đăng nhập MinT Learning' })).toBeVisible();
  for (const file of ['mau-de-word.docx', 'mau-de-excel.xlsx']) {
    const response = await request.get('/mint-learning/' + file);
    expect(response.ok()).toBeTruthy();
    expect((await response.body()).subarray(0, 2).toString()).toBe('PK');
  }
});

const formats = [
  { name: 'qa.docx', data: docxFixture, type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', prompt: 'Nội dung Word kiểm thử', answer: 'B' },
  { name: 'qa.pdf', data: pdfFixture, type: 'application/pdf', prompt: 'PDF fixture prompt', answer: 'D' },
  { name: 'qa.xlsx', data: excelFixture, type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', prompt: 'Nội dung Excel kiểm thử', answer: 'C' },
];
for (const format of formats) {
  test('imports ' + format.name + ' without making live data', async ({ page }) => {
    await page.goto('/mint-learning/');
    await page.getByLabel('Chọn tệp đề').setInputFiles({ name: format.name, mimeType: format.type, buffer: format.data() });
    await expect(page.getByText('1 mục phát hiện', { exact: false })).toBeVisible();
    await page.locator('summary').filter({ hasText: format.prompt }).click();
    await expect(page.getByLabel('Nội dung câu hỏi')).toHaveValue(format.prompt);
    await expect(page.getByRole('textbox', { name: 'Đáp án', exact: true })).toHaveValue(format.answer);
    await expect(page.getByText('Chưa có tệp đã lưu')).toBeVisible();
  });
}
