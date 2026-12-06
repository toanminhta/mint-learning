# Kiến trúc MinT Learning

GitHub Pages phục vụ bản build React/Vite dưới đường dẫn thư mục của repository. HashRouter xử lý điều hướng. Mã OAuth PKCE được trao đổi tại URL gốc của ứng dụng trước khi kiểm tra vai trò. Supabase Auth xác thực tài khoản Google, còn PostgreSQL xác định vai trò, trạng thái và quyền lớp từ dữ liệu máy chủ.

## Dữ liệu và ranh giới quyền

Schema `mint` giữ dữ liệu nghiệp vụ, bật RLS và giới hạn quyền truy cập trực tiếp. Các RPC trong `public` kiểm tra danh tính, trạng thái tài khoản, tài nguyên và mục đích truy cập. Tài liệu gốc và tệp riêng tư nằm trong Storage private. Các tệp đề chỉ được mở bởi giáo viên sở hữu. Học sinh nhận dữ liệu bài làm đã lọc từ RPC.

## Nhập và công bố

Bộ đọc định dạng chạy theo yêu cầu trong trình duyệt giáo viên. Thông tin tài liệu và vị trí Storage được cấp bởi máy chủ. Bản trích xuất chờ duyệt giữ dòng hoặc thứ tự từ nguồn. Giáo viên sửa bản đọc và xác nhận trước khi lưu ngân hàng. Bản công bố cố định phiên bản câu hỏi đã chọn và lớp được phép truy cập. Các lượt làm lưu thứ tự câu, phương án và phiên bản để bảo toàn lịch sử.

## Làm bài và chấm điểm

PostgreSQL chọn câu hỏi từ phạm vi đã công bố, áp dụng giới hạn đề và thời gian máy chủ. Lưu câu trả lời là thao tác idempotent theo câu hỏi. Nộp bài và tính điểm chạy trong giao dịch. Hệ thống chỉ trả đáp án theo thời điểm và cài đặt công bố. Dữ liệu báo cáo được tính từ các lượt làm và lớp đã được cấp quyền.

## Hỏi giáo viên

Edge Function xác thực phiên và lưu yêu cầu cùng một công việc email. PostgreSQL chọn người nhận theo lớp và lấy Reply-To từ danh tính Google. Worker giữ khóa thuê cho từng công việc và gửi bằng Resend với khóa idempotency. Hệ thống ghi nhận trạng thái theo phản hồi của nhà cung cấp. Giáo viên trả lời từ Gmail.

## Schema PostgreSQL

| Nhóm | Bảng |
| --- | --- |
| Lớp và tài khoản | `profiles`, `grades`, `classes`, `class_invites`, `class_memberships`, `enrollment_requests`, `enrollment_limits` |
| Tệp và bản duyệt | `source_files`, `file_versions`, `file_access_scopes`, `question_import_items` |
| Ngân hàng | `questions`, `question_versions`, `question_answer_keys` |
| Đề và đối tượng | `activities`, `activity_sources`, `activity_classes`, `activity_questions`, `assignment_targets` |
| Lượt làm và chấm | `exam_attempts`, `attempt_questions`, `student_answers`, `question_scores`, `exam_results`, `manual_grading`, `grade_history` |
| Gửi thắc mắc | `support_requests`, `support_attachments`, `email_outbox`, `email_delivery_logs` |
| Thông báo, kiểm toán | `notifications`, `audit_logs` |

`activities` dùng chung cho tự luyện, kiểm tra và giao bài. Vai trò nằm trên hồ sơ với ràng buộc giá trị. Phương án thuộc phiên bản câu hỏi, khóa đáp án nằm ở bảng riêng. Mỗi lượt làm tham chiếu các phiên bản đã chốt khi công bố và lưu câu trả lời theo từng vị trí.
