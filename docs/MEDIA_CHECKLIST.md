# Media V3 · Kiểm tra khi nhận dự án

Bản tích hợp đã có code. Điểm vào là Media → Import → Connected cameras. Không cần bật FTP để duyệt thẻ theo các đường dưới đây. BLE điều khiển chụp qua DinMeter và luồng truyền file từ máy ảnh là hai kết nối riêng.

| Đường thử | Xác nhận trên máy thật |
|---|---|
| Sony Wi-Fi | Trên A6700, A7 IV hoặc máy có sẵn, kết nối trước, kiểm tra khả năng Sony Remote rồi thử từng khe thực tế. Kiểm tra Standard PTP riêng nếu đường Sony Remote không hỗ trợ. Ghi lại chế độ máy và opcode trả lỗi. |
| Canon Wi-Fi | Bật CCAPI nếu máy có hỗ trợ. Kiểm tra từng storage và thư mục, phân trang hai chiều, thumbnail, ảnh gốc, thuộc tính và lỗi xác thực. |
| USB-C | Dùng cáp dữ liệu. Kiểm tra USB truyền ảnh qua ImageCaptureCore riêng với USB Remote dùng chung phiên điều khiển. Nếu bị giữ phiên, đóng Remote trước khi thử chế độ truyền ảnh. |
| FTP Inbox | Thử riêng khi app mở, chuyển nền và mở lại. Không gộp kết quả với duyệt thẻ trực tiếp. |

## Kết quả trên máy thật

- 2026-12-22 (bản main 965ec1b): chủ dự án xác nhận nhập được cả JPG và RAW từ thẻ qua Wi-Fi, bằng kết nối Live Control. Chưa ghi model, firmware, khe và chưa so byte bằng cmp. Các đường khác chưa thử.
- 2026-12-23 (bản main 082752e): chủ dự án xác nhận lấy được ảnh từ thẻ A7 IV (ILCE-7M4) qua router Wi-Fi ở nhà. Hai lỗi được báo: thumbnail tải hơi lag, và mở lại thẻ phải kéo xuống mới đủ ảnh. Bản sửa chưa thử trên máy thật.

## Bộ ảnh thử

1. Chụp trước khi mở app. Có JPEG, RAW, RAW+JPEG, file đánh dấu Protect, ảnh trùng tên khác thư mục hoặc khác thẻ. Duyệt hơn một trang.
2. Xác nhận lưới ba cột, cuộn, lọc, chọn nhiều ảnh, Load more và số file. Nhấn giữ để mở Preview hoặc Retry thumbnail. All loaded chỉ chọn phần đã tải danh sách và đang hiển thị.
3. Xem Model/CardCache.swift và Views/Media/MediaImportSheet.swift. Cache thumbnail trên đĩa dọn theo tuổi 7 ngày và ngưỡng 96 MiB khi chạy prune. Ảnh thumbnail được bỏ khỏi ô khi ô biến mất, bản đã giải mã nằm trong bộ nhớ đệm chung tối đa 64 MiB. Kiểm tra bằng Instruments khi cuộn liên tục.
4. Chọn chuyển nguyên bản vào Media và thử lưu thêm sang Photos. Kiểm tra từng file gốc bằng cmp trên Mac. Thumbnail hoặc ảnh review 400 KB không chứng minh tải file gốc thành công.
5. Ngắt mạng khi tải, nối lại cùng nguồn, kiểm tra Retry và xử lý file thiếu. Có thể phải tải lại từ đầu nếu máy không hỗ trợ đọc từng phần. Thử quay về Live View và nhận ảnh mới.
6. Không coi thử nghiệm bằng dữ liệu giả là xác nhận hỗ trợ thân máy. Ghi rõ model, firmware, iOS, đường truyền, chế độ USB, khe, bước đầu tiên lỗi, mã lỗi và dung lượng. Không ghi vào thẻ. Không hứa lấy ảnh sau khi tắt nguồn hay tiếp tục tải khi iOS đình chỉ app.

Xem iOS/GeoPix/docs/AI_HANDOFF_MEDIA_V3_VI.md để tra các tệp, thao tác và ca hồi quy chi tiết. Các log chạy chung nằm ở Tests/ALL_IN_ONE.log.
