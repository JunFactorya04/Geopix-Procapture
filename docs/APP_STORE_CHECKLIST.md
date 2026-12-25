# Rà soát trước khi nộp App Store (13/12/2026)

## Đã đạt trong mã nguồn
- Build bằng Xcode 26 / iOS 26 SDK (CI macos-26). Tối thiểu iOS 17, chỉ iPhone, dọc.
- Privacy Manifest (`PrivacyInfo.xcprivacy`) cho app và widget: không theo dõi, không thu thập dữ liệu; lý do API UserDefaults `CA92.1`.
- Chuỗi xin quyền: Mạng cục bộ (`NSLocalNetworkUsageDescription` + `NSBonjourServices`), Camera (quét mã QR WiFi), Vị trí khi dùng app (`NSLocationWhenInUseUsageDescription`: hiện nơi đang đứng ở trang Device và lấy múi giờ để đặt giờ máy ảnh; chỉ lưu trên máy, tên nơi do Apple tra). Mỗi quyền chỉ xin khi người dùng bấm tính năng cần nó.
- ATS: chỉ mở HTTP cho mạng cục bộ (`NSAllowsLocalNetworking`, `192.168.4.1`, `geopix.local`); máy ảnh Canon nối bằng địa chỉ IP nên không cần ngoại lệ thêm.
- `ITSAppUsesNonExemptEncryption = false` (không tự mã hóa, khỏi hỏi xuất khẩu mỗi lần nộp).
- Entitlement Hotspot Configuration (vào WiFi của box). Phải bật capability này cho App ID trên developer.apple.com.
- Live Activity + Dynamic Island (`NSSupportsLiveActivities`, widget extension `tw.geopix.procapture.widgets`), cùng version/build với app.
- Background mode duy nhất: `bluetooth-central` (giữ kết nối BLE với box để cập nhật trạng thái và Live Activity). Có `NSBluetoothAlwaysUsageDescription`; app chỉ bật Bluetooth khi người dùng bấm "Pair over Bluetooth".
- Bonjour `_geopix._tcp` để tìm box trên router (Local Network).
- Chế độ demo dựng sẵn ("Try the demo box") để App Review dùng thử không cần phần cứng (Guideline 2.1).
- Icon 1024 px, màn hình khởi động tự tạo, hỗ trợ Dark Mode, Dynamic Type.
- Live View nhiều máy (14/12/2026): tìm máy Canon/Sony bằng cách hỏi từng địa chỉ trong mạng (unicast, không cần entitlement multicast). Quyền Mạng cục bộ chỉ hiện khi người dùng mở tab Live View; chuỗi giải thích đã nhắc tới máy ảnh. `getifaddrs` không nằm trong danh sách API cần khai lý do. "Try the demo camera" cho App Review dùng thử màn live, lưới 2 máy dùng ảnh mô phỏng.

## Việc của bạn khi nộp
- Apple Developer Program, tạo App ID `tw.geopix.procapture` và `tw.geopix.procapture.widgets`, bật Hotspot Configuration.
- App Privacy trên App Store Connect: chọn "Data Not Collected".
- URL Chính sách quyền riêng tư (bắt buộc) và URL hỗ trợ.
- Ảnh chụp màn hình 6.9" (có thể lấy từ CI demo).
- Ghi chú cho App Review (dán nguyên văn):
  > Geopix controls the Geopix camera-trigger box (our hardware) over Bluetooth LE, the user's WiFi router, or the box's own WiFi. The bluetooth-central background mode keeps the Bluetooth link to the box while a capture job runs, so its status and Live Activity stay current with the phone locked. Reviewers without the hardware can tap "Try the demo box" on the first screen: every tab then runs against a built-in simulated box. In the Live View tab, "Try the demo camera" opens the camera console on a simulated lens; real cameras (Canon EOS with CCAPI, Sony Alpha with PC Remote) are found on the same WiFi or iPhone hotspot. The camera is only used to scan the WiFi QR code shown on the box.

## Rủi ro còn lại
- Chưa thử với box thật và máy Canon/Sony thật; chưa đo fps khi chạy 2 máy cùng lúc.
- Sony bật Access Authentication cần đường hầm SSH (chưa làm): hướng dẫn người dùng tắt Access Authen.
- Box A (hub) + Box B: hub đã chuyển tiếp trạng thái của box đang xem qua ESP-NOW, app đọc det/d của B trực tiếp. Từ 3 box phụ trở lên mới cần firmware gửi nhiều box cùng lúc.
- Phần BLE và router cần firmware theo BLE_HANDOFF.md; App Review có thể hỏi video quay app chạy với box thật, nên chuẩn bị sẵn.
