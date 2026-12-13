# Sony live view + control on iPhone: research (13/12/2026)

## Kết luận
Không dịch ngược Sony Camera Remote SDK. SDK chỉ có thư viện máy tính (Windows/macOS/Linux, mã đóng), và giấy phép cấm dịch ngược, nên app dùng nó có thể bị gỡ khỏi App Store.
Đường đúng là **Sony Camera Remote Command**: tài liệu chính thức của Sony liệt kê lệnh PTP (phần mở rộng của chuẩn ISO PTP), viết được trên mọi nền tảng, kể cả iOS bằng Swift.
- Miễn phí, app dùng nó được phép bán. Sony chỉ cấp cho **doanh nghiệp**: Geopix nộp đơn qua trang của Sony.
- Truyền qua USB, LAN có dây và **WiFi (PTP-IP, có từ bản 2024.1.0)**.
- Có: đổi thông số, bấm chụp, **live view**, tải ảnh. Bản 2.x thêm hơn 300 lệnh, peaking, zebra.
- Bản 2.02.00 (06/2026) cảnh báo: một số lệnh "Camera Control PTP 2" có thể ngừng chạy trên vài máy từ 2027. App nên dùng bộ lệnh mới.

## App như Monitor+ làm thế nào
- Monitor+ chạy qua WiFi (a7R IV, a9 II, a7C, a7S III, a1, ZV-1, FX3 trở lên) và cáp USB (thêm a7 III, a7R III, a6x00). Trang của họ không nói dùng SDK hay PTP.
- Trên iPhone chỉ có hai đường kỹ thuật, và cả hai đều là PTP:
  - **WiFi:** PTP-IP qua TCP cổng 15740 (chuẩn CIPA DC-005), viết bằng Network.framework.
  - **USB:** ImageCaptureCore `ICCameraDevice.requestSendPTPCommand` gửi lệnh PTP thô qua cáp. Trên diễn đàn Apple có người hỏi đúng câu "gửi lệnh PTP như Monitor+".
- Mã nguồn mở tham khảo (MIT): `watsonmw/alphawire` (C, live view, focus, thuộc tính qua USB/TCP). Chỉ đọc để hiểu luồng, lệnh thì lấy theo tài liệu chính thức của Sony.

## Cách gắn vào app
- Đã có `CameraTransport` (Canon CCAPI). Thêm `SonyPTPTransport`:
  1. **Lớp PTP-IP chung:** kênh lệnh + kênh sự kiện, OpenSession, gói dữ liệu. Theo chuẩn công khai, làm được ngay.
  2. **Lệnh Sony:** live view (lấy ảnh JPEG liên tục), MF near/far, thông số (Tv/Av/ISO/WB), nửa nhấn/chụp. Chờ tài liệu Camera Remote Command.
- Trên máy ảnh: bật "Điều khiển từ xa qua PC/điện thoại" và cài "Access Authen." (xác thực) trong menu Mạng. Các đời mới bắt buộc bước này.
- Thêm dịch vụ Bonjour/SSDP nếu cần tìm máy tự động, và mục Local Network đã có trong Info.plist.

## Nguồn
- Sony Camera Remote Command: https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html
- Sony press release (04/2024): https://www.sony.eu/presscentre/sony-enables-remote-control-of-a-wide-camera-range-through-iso-ptp-protocol-through-proprietary-extension
- Monitor+: https://monitorplus.cc/
- Apple ImageCaptureCore PTP pass-through: https://developer.apple.com/forums/thread/748835
- alphawire (MIT): https://github.com/watsonmw/alphawire
