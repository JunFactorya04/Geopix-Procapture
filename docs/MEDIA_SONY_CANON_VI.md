# GeoPix Media • Sony, Canon và USB‑C

> Tài liệu V2. Dùng [hướng dẫn V3](AI_HANDOFF_MEDIA_V3_VI.md) cho bản hiện tại, bao gồm tên bản vá và chế độ Sony Remote.

Bản thử nghiệm dựa trên f4f82c4. Giữ bản gốc làm điểm quay lại. Chưa xác nhận trên máy ảnh thật hoặc Xcode. Không có lệnh ghi hay xóa thẻ trong phần nhập ảnh mới.

## Cài đặt

Bản All in One đã tích hợp Media V3. Xem AI_HANDOFF_MEDIA_V3_VI.md trước khi test. Các thông tin dưới đây chỉ mô tả vòng V2.

## Kiểm tra nhanh bằng thẻ có sẵn ảnh
1. Chụp sẵn ít nhất một JPEG, một RAW và một cặp RAW+JPEG trước khi mở GeoPix. Ghi lại tên file, dung lượng, vị trí thư mục và thẻ. Đánh dấu Protect một ảnh.
2. Thử từng đường kết nối bên dưới. Mở Media → Import → Connected cameras. Chọn máy. Dùng All ở bộ lọc và All ở bộ chọn định dạng để xem toàn bộ loại file đã nhận diện. Bấm Load more nếu chưa thấy ảnh cần tìm. All loaded chỉ chọn các ảnh đã tải danh sách và đang hiển thị theo bộ lọc.
3. Thử JPEG, RAW, RAW + JPEG. Chọn 2 ảnh, nhập vào Media. Nếu muốn lưu vào Photos, bật Also save to iPhone Photos. Kiểm tra file xuất so với thẻ bằng cmp trên Mac. Chỉ so sánh file gốc, tránh bản chỉnh sửa hoặc bản do Photos chuyển đổi.
4. Mở lại thư viện, thử chuyển thẻ và kiểm tra hai ảnh trùng tên trong hai thư mục khác nhau. Kiểm tra trạng thái Protect. Nếu máy không cung cấp thuộc tính, giao diện báo chưa rõ.
5. Kiểm tra việc trở lại Live View và nhận New shots. Để thử phục hồi, ngắt Wi‑Fi trong một lượt tải và kết nối lại cùng máy, cùng thẻ. Mở lại trang có file còn thiếu, bấm Retry. Không rút thẻ hay tắt máy khi đèn truy cập thẻ còn sáng.

## Đường kết nối
| Đường | Cách thử | Giới hạn |
|---|---|---|
| Sony Wi‑Fi | Kết nối Live View như cũ rồi chọn Try card | PTP/IP chuẩn. Sony có thể chỉ cho lấy ảnh mới trong PC Remote. Không có phiên nhập riêng của Creators’ App. |
| Canon Wi‑Fi | Kết nối máy đã bật CCAPI. Chọn máy trong Import. | Tùy firmware, có thể thiếu thông tin Protect, ngày, kích thước hoặc HTTP Range. |
| USB trực tiếp | Thoát kết nối Remote của máy trong app, mở Media trước khi cắm cáp dữ liệu. Sony chọn MTP. Canon chọn chế độ truyền ảnh mà thân máy hỗ trợ. Cho phép truy cập nội dung. | ImageCaptureCore phải trả catalog. Một số máy gộp hai thẻ hoặc không báo tên thư mục. |
| USB Remote | Mở Live View rồi kết nối máy trong chế độ điều khiển. Thử đọc thẻ trong Media. | Dùng chung phiên PTP điều khiển. Nếu máy từ chối, đóng Remote và dùng USB trực tiếp. |

Chỉ Live View đang được chọn mới tự kết nối điều khiển khi phát hiện thiết bị. Mục USB đã lưu kiểu cũ chỉ tự khớp khi có đúng một máy cùng hãng. Nếu có nhiều máy, chọn lại thiết bị ở danh sách phát hiện. Kết nối khác hoặc đổi cổng có thể làm thay đổi ID và cần duyệt lại.

## Cách đọc kết quả
- PTP đọc GetStorageIDs → GetObjectHandles → GetObjectInfo → GetThumb. Chỉ khi chọn nhập mới gọi GetObject hoặc GetPartialObject. Mỗi đợt tối đa 30 file PTP/CCAPI. USB trực tiếp đợi catalog rồi chia 60 file mỗi đợt. Không giới hạn tổng ở 500. Không giả định ID PTP là số khe vật lý hay thứ tự thời gian.
- Live View → Copy connection log. Tìm Sony card, Canon card, Card grid, USB card và Media import. Chỉ cần chia sẻ dòng liên quan sau khi ẩn tên riêng và địa chỉ. 0x2005 là lệnh không được hỗ trợ trong phiên này, 0x200F là bị từ chối, 0x2019 là đang bận. Mã bận PTP được thử lại tối đa 3 lần. Trống danh sách không chứng minh thẻ trống.
- Nếu đã có tên file nhưng không có ảnh thu nhỏ, kiểm tra GetThumb hoặc thumbnail của CCAPI. Khi lỗi, ô ảnh hiện tên. Thử lấy một JPEG rồi đối chiếu file.
- Khi đọc PTP, app hạn chế lấy khung Live View trong lúc lệnh đọc thẻ đang chạy. Không chuyển chế độ máy tự động. Trường hợp mất phản hồi có thể phải kết nối lại.

## Cache và phục hồi
Danh sách Retry lưu ID của file chưa hoàn tất trên iPhone, không chứa file gốc. Chỉ thử lại khi anh chọn. Bộ nhớ đệm thumbnail cho file có dung lượng và mốc thời gian, dọn định kỳ với mục tiêu 96 MiB và 7 ngày. iOS có thể thu hồi cache. Chống trùng theo nguồn, bộ nhớ, thư mục và thông tin file nếu có. Máy không báo đủ metadata có thể phải tải lại để so nội dung. Ảnh cũ chưa có ID hoặc nhập qua đường khác có thể xuất hiện lại.

Tải từng khối 2 MiB khi PTP hỗ trợ GetPartialObject hoặc USB cho đọc theo offset và file có phiên bản. Canon HTTP cần Range và ETag mạnh. Khi nối lại, app đối chiếu phần đầu rồi kiểm tra dung lượng cuối. Đây không phải xác minh toàn bộ nội dung với máy ảnh. Nếu không hỗ trợ, tải nguyên file khi có thể. Đường GetObject nạp RAM giới hạn 128 MiB. Chọn USB truyền ảnh cho file lớn. Chưa tích hợp BLE đánh thức, chưa đảm bảo tải nền khi iOS đình chỉ ứng dụng.

## Kiểm thử độc lập
Chạy ở thư mục project với Python 3 và swiftc trong PATH.
- python3 scripts/test_card_core.py
- python3 scripts/test_usb_reader.py
- python3 scripts/test_card_import.py

Các script biên dịch phần Swift liên quan từ source, mô phỏng máy ảnh và callback. Bài Media thay digest bằng dữ liệu mẫu để kiểm thử trên Linux. Chúng không kiểm tra ABI của framework Apple, giao diện SwiftUI, quyền truy cập thiết bị, hiệu năng trên thẻ thật hoặc luồng BLE. Cần chạy thêm các XCTest trong project trên Xcode.
