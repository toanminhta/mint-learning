# Báo cáo bàn giao MinT Learning

MinT Learning gồm ứng dụng React/TypeScript, sáu migration PostgreSQL, hai Supabase Edge Functions và workflow kiểm thử, build, triển khai GitHub Pages. Cách cài và dùng nằm trong [README](README.md). Các bước kết nối dịch vụ nằm trong [DEPLOYMENT](DEPLOYMENT.md).

## Giáo viên tải và công bố đề

- Đọc DOCX, PDF có lớp văn bản, XLSX, CSV, TXT và JSON. Bản đọc trước ghi câu thiếu đáp án, nội dung trùng và định dạng cần đối chiếu.
- Lưu tệp nguồn riêng tư, phân loại theo khối, môn, chủ đề, loại đề và phạm vi lớp. Chỉ câu giáo viên xác nhận mới vào ngân hàng.
- Công bố bài riêng cho lớp hoặc học sinh được chọn. Ngân hàng kiểm tra chính thức dùng nguồn dành cho kiểm tra. Mọi lượt làm giữ phiên bản câu hỏi và thứ tự lúc bắt đầu.
- Hỗ trợ tự luyện theo số câu, dạng và độ khó, kiểm tra có thời lượng và giao bài có hạn. PostgreSQL lưu bài, xác định thời hạn và chấm điểm. Giáo viên chấm tự luận, xem thống kê và xuất Excel/CSV.

## Học sinh hỏi giáo viên

Chatbox lấy tên, lớp và Gmail từ hồ sơ hiện hành. Edge Function xác thực phiên, lấy người nhận theo lớp, lưu thắc mắc rồi gọi hàng đợi Resend. Học sinh theo dõi trạng thái trong ứng dụng. Gmail của học sinh là Reply-To cho thư giáo viên nhận. Khi hỏi một câu cụ thể, email kèm tên bài, mã lượt, số câu và nội dung được phép xem.

## Kiểm thử nhập đề và giao diện

Playwright chạy bản build trong Chromium ở hai kích thước desktop và điện thoại. Bộ kiểm thử kiểm tra đọc ba định dạng DOCX, PDF và XLSX, giá trị đáp án đã trích, trạng thái chưa lưu tệp, tải mẫu và tải lại đường dẫn HashRouter dưới thư mục /mint-learning/. Bộ kiểm thử đơn vị kiểm tra câu thiếu đáp án, câu trùng, công thức hỏng và tệp sai định dạng. Mẫu Word được xem từng trang bằng trình dựng DOCX trong Chromium. Mẫu Excel được kiểm tra bố cục và cấu trúc workbook đã lưu.

## Kiểm thử phân quyền và làm bài

Sáu migrations được chạy trên PostgreSQL nhúng. Bộ kiểm thử xác minh tài khoản chờ duyệt hoặc bị khóa, truy cập chéo lớp và khối qua RPC, quyền đối với tệp nguồn private, trường hợp chưa có đề, duyệt có giao dịch, số câu tự luyện chính xác, lưu lại phiên bản cũ sau khi sửa nguồn, chấm trắc nghiệm và tự luận, thời điểm mở đề, hết hạn, nộp lại và thời điểm xem đáp án kiểm tra.

## Kiểm thử email

Bộ kiểm thử PostgreSQL xác minh đúng giáo viên, Reply-To, quyền gọi RPC nội bộ, giới hạn gửi và công việc gửi lại. Bộ kiểm thử Resend dùng lớp vận chuyển mô phỏng để kiểm tra payload văn bản, lỗi nhà cung cấp và khóa idempotency. Deno kiểm tra cả hai Edge Functions.

## Kiểm thử cài đặt và build

Bản cài sạch dùng `npm ci` với lockfile đã xác minh. Kết quả cục bộ đạt 12 kiểm thử Vitest, 7 mục kiểm thử PostgreSQL và 8 kiểm thử Playwright. TypeScript, ESLint, build và kiểm tra bản đóng gói cũng đạt. Tệp SQL Editor được đối chiếu với sáu migration, chạy trên PostgreSQL nhúng và được kiểm tra bảo toàn schema khi chạy lại. Artifact Pages chỉ được công bố sau khi CI của nhánh chính đạt.

Bản build kết nối đã được thử trong Chromium dưới một URL HTTPS mô phỏng GitHub Pages. Tài khoản chưa đăng nhập được chuyển về màn hình Google khi mở lại đường dẫn con. Yêu cầu OAuth dùng PKCE, gửi đến project Supabase đã cấu hình và có địa chỉ trả về đúng thư mục repository.

Các vấn đề được xử lý trong lúc kiểm thử gồm cây phụ thuộc npm khi cài sạch, tùy chọn PDF.js đã bị loại khỏi API, nhãn trường đáp án trùng phần gợi ý khi đọc bằng công nghệ hỗ trợ, và việc đóng máy chủ thử nghiệm khi Playwright kết thúc trên Windows.

## Phần cần xác minh trên môi trường thật

Dự án Supabase `ohkytzpfwgrwgxbprzfm` đã chấp nhận URL và publishable key trong yêu cầu kiểm tra Auth chỉ đọc. Tại thời điểm kiểm tra, dự án cho phép đăng ký mới và Google OAuth đang tắt. Cần chạy `supabase/bootstrap.sql`, bật Google và xuất bản GitHub Pages để nghiệm thu luồng thật. Email dùng transport mô phỏng trong kiểm thử. Kiểm tra gửi và trả lời cần cấu hình Resend và Edge Functions. PDF scan cần OCR trước khi nhập. Với hình trong PDF, giáo viên đính kèm ảnh tại màn hình duyệt.

[Kiến trúc và schema](ARCHITECTURE.md) · [Bảo mật](SECURITY.md) · [Hướng dẫn nhập đề](docs/NHAP-DE.md)
