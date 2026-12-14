# Chuẩn bị tệp đề

Chọn **Mẫu Word** hoặc **Mẫu Excel** trong Kho đề tải lên. Mỗi tệp tối đa 10 MB và 500 câu nhận diện được. PDF tối đa 200 trang.

## Nhập nhiều đề cùng lúc

1. Trong **Kho đề tải lên**, chọn hoặc kéo thả từ 2 đến 10 tệp. Chọn **Thêm tệp** nếu còn thiếu.
2. Chọn từng đề trong danh sách để sửa tên và chủ đề được điền theo tên tệp. Chọn khối, môn, loại đề, độ khó mặc định và lớp. Nếu các đề dùng chung những thông tin này, chọn **Áp dụng cho các tệp khác**. Thao tác này giữ nguyên tên và chủ đề riêng của từng đề.
3. Bấm **Lưu và duyệt** để lưu các tệp đã đủ thông tin và mở bản duyệt của chúng. Số trong ngoặc là số tệp sẽ lưu. Có thể **Lưu riêng tệp này** nếu cần. Tệp hỏng hoặc chưa chọn lớp không cản các tệp khác.
4. Chọn từng đề, mở câu để đối chiếu, sửa đáp án hoặc bỏ chọn **Lưu câu này**. Có thể chuyển qua lại giữa các đề trong danh sách mà vẫn giữ chỉnh sửa.
5. Chọn **Lưu vào ngân hàng**, bỏ chọn những tệp cần xem lại rồi xác nhận. Nút **Duyệt riêng tệp này** chỉ duyệt đề đang mở. Các đề còn chờ duyệt có thể mở lại từ kho. Hãy duyệt các chỉnh sửa muốn giữ trước khi rời trang.
6. Nếu có lỗi, chọn tệp báo **Cần xử lý** để sửa và thử lại. Tệp đã duyệt vẫn nằm trong ngân hàng. Sau khi hoàn tất, giáo viên tạo và công bố bài cho lớp ở bước riêng.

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
