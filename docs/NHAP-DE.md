# Chuẩn bị tệp đề

Chọn **Mẫu Word** hoặc **Mẫu Excel** trong Kho đề tải lên. Mỗi tệp tối đa 10 MB và 500 câu nhận diện được. PDF tối đa 200 trang.

## Word, PDF có văn bản và TXT

Bắt đầu mỗi câu bằng `Câu 1.` hoặc `Question 1.`. Sang dòng cho các phương án `A.` đến `D.`. Dùng một dòng `Đáp án: B` cho đáp án và một dòng `Lời giải:` cho nội dung đã có. Với dạng khác, thêm dòng `Dạng câu:` cùng tên dạng ở danh sách dưới đây. Tệp TXT cần UTF-8.

Mammoth đọc được đoạn văn, bảng đúng cấu trúc và ảnh PNG/JPEG nhúng trong nhiều tài liệu Word. PDF.js đọc phần văn bản của PDF và báo các trang thiếu văn bản. Đối chiếu thứ tự câu nếu PDF có nhiều cột. Với PDF scan, quét OCR hoặc xuất từ bản gốc có chữ trước rồi nhập. Gắn lại hình PDF từ màn hình duyệt khi câu cần hình. Dùng `$…$` hoặc `\(…\)` cho biểu thức KaTeX.

## Excel, CSV và JSON

Một dòng cho mỗi câu. Cột **Câu hỏi** giữ nội dung. Có thể thêm **Dạng câu**, **A** đến **D**, **Phương án**, **Cột phải**, **Đáp án**, **Độ khó**, **Điểm**, **Sai số**, **Đơn vị**, **Lời giải** và **Tiêu chí chấm**. CSV dùng cùng tiêu đề và mã hóa UTF-8. Excel dùng giá trị hiển thị trong ô.

JSON nhận mảng câu hoặc đối tượng có thuộc tính `questions`. Các trường tương đương là `prompt`, `kind`, `options`, `right`, `answer`, `difficulty`, `points`, `tolerance`, `unit`, `explanation` và `rubric`.

| Dạng | Đáp án cần duyệt |
| --- | --- |
| Trắc nghiệm một đáp án (`single`) | Chữ cái A–D |
| Trắc nghiệm nhiều đáp án (`multi`) | Chữ cái phân cách bằng dấu `|` |
| Đúng / Sai (`boolean`) | Đúng hoặc Sai |
| Đúng / Sai nhiều mệnh đề (`statements`) | Đúng hoặc Sai theo thứ tự, phân cách bằng `|` |
| Trả lời bằng số (`number`) | Giá trị số, sai số và đơn vị khi cần |
| Trả lời ngắn (`text`) | Đáp án được chấp nhận, cách nhau bằng `|` |
| Điền vào chỗ trống (`blank`) | Các cách điền được chấp nhận, cách nhau bằng `|` |
| Ghép đôi (`match`) | Ký tự cột phải ứng với từng mục cột trái, cách nhau bằng `|` |
| Tự luận (`essay`) | Tiêu chí chấm nếu có |
| Tự luận có ảnh (`essay_image`) | Tiêu chí chấm nếu có, học sinh có thể đính kèm ảnh bài làm |

Kết quả trích xuất là bản đọc trước. So sánh tổng số mục với số câu trong tài liệu. Khi bộ đọc báo không nhận diện được một mục, chỉnh bố cục nguồn hoặc cập nhật tệp bằng phiên bản mới rồi duyệt. Khi một đáp án hoặc công thức đọc sai, sửa mục tương ứng trước khi xác nhận. Các tệp mẫu chỉ minh họa định dạng.
