# Bảo mật MinT Learning

- Supabase Auth xác thực JWT. PostgreSQL đối chiếu Gmail trong `auth.users` với danh tính Google đã xác thực trong `auth.identities`. `profiles` do máy chủ quản lý vai trò và trạng thái. Yêu cầu gia nhập được duyệt theo giáo viên của lớp.
- Mọi bảng nghiệp vụ bật RLS trong schema riêng `mint`, không cấp quyền bảng trực tiếp cho vai trò trình duyệt. Các RPC công khai được cấp theo vai trò kỹ thuật Supabase, dùng `search_path` rỗng, và kiểm tra tài khoản, tài nguyên hoặc phạm vi lớp trong hàm.
- Bốn bucket riêng tư lưu nguồn, hình câu hỏi, ảnh bài nộp và ảnh thắc mắc. Chính sách Storage kiểm tra ID phiên bản, lượt làm và quyền hiện hành. Liên kết tải có thời hạn 90 giây.
- Tệp nguồn có giới hạn 10 MB, ảnh có giới hạn 2 MB. Mã nhập kiểm tra cấu trúc tệp trước khi trích xuất. Edge kiểm tra dữ liệu ảnh thắc mắc và SHA-256 của nội dung trước khi gửi đi.
- Mỗi câu hỏi truy ngược tới mục nhập, phiên bản và tệp nguồn qua khóa ngoại. Đáp án ở bảng riêng. Học sinh nhận dữ liệu câu hỏi qua RPC đã lọc. Kiểm tra chính thức dùng tệp phân loại kiểm tra để chặn việc dùng cùng nguồn cho tự luyện.
- Bản công bố đóng băng các phiên bản câu hỏi. Lượt làm lưu thứ tự cố định, thời hạn máy chủ và phiên bản câu trả lời. Chấm điểm nằm trong cơ sở dữ liệu. Tab học sinh chỉ giữ bản nháp tạm khi cần đồng bộ lại.
- Edge gửi email văn bản thuần. Người nhận và Reply-To đến từ máy chủ. Ba yêu cầu mới trong 10 phút và 12 yêu cầu trong 24 giờ cho mỗi học sinh. Khóa duy nhất cho từng yêu cầu, khóa thuê công việc và khóa idempotency Resend giới hạn bản gửi trùng. Worker dừng gửi lại trong cửa sổ dưới 24 giờ của Resend.
- Các khóa backend và email chỉ có trên Supabase. CI kiểm tra đường dẫn build và các mẫu secret hoặc dữ liệu kiểm thử phổ biến. Tài liệu, điểm và thông tin học sinh cần được giữ trong hệ thống và sao lưu riêng.
- Chỉ đưa dữ liệu học sinh thật vào sau khi chủ dự án hoàn tất cấu hình OAuth, phạm vi Storage, quy trình xét duyệt, email và chính sách lưu giữ của đơn vị. Trang **Quyền riêng tư** mô tả nội dung chuyển đến giáo viên khi học sinh gửi thắc mắc.

[Supabase Edge Function Auth](https://supabase.com/docs/guides/functions/auth), [Chống trùng email của Resend](https://resend.com/changelog/idempotency-keys)
