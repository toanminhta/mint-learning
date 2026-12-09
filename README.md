# MinT Learning

Nền tảng tiếng Việt cho giáo viên và học sinh THCS khối 6–9. Giáo viên đưa tài liệu vào ngân hàng, duyệt câu hỏi và công bố cho lớp. Học sinh luyện tập, làm bài kiểm tra, xem kết quả và gửi thắc mắc cho giáo viên qua email.

## Chạy trên máy

Cài Node.js 24 LTS, mở terminal tại thư mục dự án và chạy:

```sh
npm ci
npm run dev
```

Mở URL Vite in ra, thường là `http://localhost:5173/`. React + Vite lấy cấu hình Supabase từ `VITE_SUPABASE_URL` và `VITE_SUPABASE_PUBLISHABLE_KEY` trong `.env.local`. Nếu mở bản ZIP, chép `.env.example` thành `.env.local` và điền hai giá trị từ Supabase. Khi để trống cả hai biến, kho đề mở ở chế độ trích xuất và xem trước trên thiết bị.

Đăng nhập và lưu dữ liệu cần khởi tạo [supabase/bootstrap.sql](supabase/bootstrap.sql) và bật Google Auth. Làm theo [DEPLOYMENT.md](DEPLOYMENT.md) để kết nối dự án và xuất bản GitHub Pages. `npm run build:pages` kiểm tra cặp biến Supabase và yêu cầu URL backend HTTPS dùng được trên web.

## Kiểm thử

```sh
npm run typecheck
npm run lint
npm test
npm run verify:bootstrap
npm run test:db
deno check supabase/functions/send-support-request/index.ts supabase/functions/process-email-outbox/index.ts
npm run build:standalone
npm run verify:dist
npx playwright install chromium
npm run test:e2e
```

Bộ kiểm thử database chạy migration và bản SQL Editor trên PostgreSQL nhúng qua PGlite, dùng bảng Auth và Storage tối thiểu để kiểm tra RPC, quyền và giao dịch. Chạy `npm run db:bootstrap` sau khi thay đổi migration để cập nhật tệp SQL Editor. Playwright chạy bản standalone dưới đường dẫn `/mint-learning/`. Test email chặn ở lớp vận chuyển và dùng dữ liệu riêng trong `tests/`.

## Sử dụng

1. Giáo viên tạo lớp, gửi mã tham gia và duyệt học sinh.
2. Trong **Kho đề tải lên**, chọn tài liệu, đánh giá các cảnh báo, nhập thông tin khối, môn, chủ đề, loại đề và phạm vi lớp.
3. Mở bản duyệt, sửa phần đọc sai và nhập đáp án thật còn thiếu. Chọn **Xác nhận duyệt** để lưu các câu vào ngân hàng.
4. Mở **Bài tập tự luyện**, **Bài kiểm tra** hoặc **Giao bài tập**. Chọn phiên bản tệp đã duyệt, lớp, cấu trúc và thời gian. Lưu bản nháp rồi chọn **Công bố**.
5. Học sinh mở mục tương ứng để bắt đầu. Giáo viên xem bài nộp ở **Chấm bài** và xuất kết quả ở **Thống kê và báo cáo**.
6. Học sinh mở **Hỏi giáo viên**. Giáo viên nhấn **Trả lời** từ Gmail để phản hồi vào Gmail đã xác thực của học sinh.

Trong **Chấm bài**, mở một bài nộp, lưu điểm từng câu tự luận rồi chọn **Gửi điểm**. Học sinh xem số điểm trong **Thông báo** hoặc mở lại bài đã nộp. Điểm bài kiểm tra có thể gửi sau giờ đóng bài.

Trong **Bài tập tự luyện**, chọn **Tạo nhóm bài** và đặt tên theo bài học, chẳng hạn **Bài 16**. Chọn **Thêm bài con** để tạo **Luyện tập 1**, **Luyện tập 2** trong nhóm, hoặc dùng **Xếp nhóm** trên bài đã có. Học sinh thấy các bài đã công bố cho lớp của mình trong từng nhóm.

Bài chưa nộp xuất hiện trước ở danh sách của học sinh. Nhóm tự luyện hoàn thành khi học sinh đã nộp tất cả bài con trong nhóm được công bố cho lớp. Thông báo do giáo viên gửi cho lớp hiển thị ở đầu trang cho đến khi học sinh đóng hoặc đánh dấu đã đọc.

### Đề kiểm tra tổng hợp theo tệp

Trong **Bài kiểm tra → Tạo bài mới**, chọn **Đề tổng hợp theo tệp**. Ở mỗi phần, bấm **Thêm tệp đề**, chọn phiên bản tệp và điền số câu cần lấy. Chẳng hạn, thêm ba dòng vào phần trắc nghiệm để lấy 2 câu từ Bài 16, 8 câu từ Bài 10 và 2 câu từ Bài 5. Làm tương tự cho phần **Đúng / Sai** và **Trả lời ngắn và tự luận**.

Chọn **Đúng / Sai nhiều mệnh đề** nếu mỗi câu có nhiều ý. Trong phần viết, **Trả lời bằng số** và **Trả lời ngắn** sử dụng đáp án đã duyệt để chấm tự động. Câu **Tự luận** và **Tự luận có ảnh** chờ giáo viên chấm. Đề tổng hợp có thể dùng các tệp đã duyệt thuộc mọi loại đề, bao gồm **Luyện tập** và **Ngân hàng chưa công bố**. Mỗi tệp cần thuộc đúng khối và được dùng cho tất cả lớp nhận đề.

Kiểm tra tổng số câu, lưu bản nháp rồi công bố. Mỗi lượt làm rút câu ngẫu nhiên theo từng dòng. Học sinh thấy các phần theo thứ tự trắc nghiệm, đúng/sai, rồi trả lời ngắn hoặc tự luận. Tùy chọn **Đảo thứ tự câu trong từng phần** trộn câu bên trong mỗi phần.

[Mẫu Word](public/mau-de-word.docx) · [Mẫu Excel](public/mau-de-excel.xlsx) · [Cấu trúc tệp và giới hạn trích xuất](docs/NHAP-DE.md)

[Tài liệu triển khai](DEPLOYMENT.md) · [Kiến trúc](ARCHITECTURE.md) · [Bảo mật](SECURITY.md) · [Kế hoạch](PLAN.md) · [Báo cáo bàn giao](BAO-CAO.md)
