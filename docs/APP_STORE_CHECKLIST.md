# Rà soát trước khi nộp App Store (13/12/2026)

## Đã đạt trong mã nguồn
- Build bằng Xcode 26 / iOS 26 SDK (CI macos-26). Tối thiểu iOS 17, chỉ iPhone, dọc.
- Privacy Manifest (`PrivacyInfo.xcprivacy`) cho app và widget: không theo dõi, không thu thập dữ liệu; lý do API UserDefaults `CA92.1`.
- Chuỗi xin quyền: Mạng cục bộ (`NSLocalNetworkUsageDescription` + `NSBonjourServices`), Camera (quét mã QR WiFi). Mỗi quyền chỉ xin khi người dùng bấm tính năng cần nó.
- ATS: chỉ mở HTTP cho mạng cục bộ (`NSAllowsLocalNetworking`, `192.168.4.1`, `geopix.local`); máy ảnh Canon nối bằng địa chỉ IP nên không cần ngoại lệ thêm.
- `ITSAppUsesNonExemptEncryption = false` (không tự mã hóa, khỏi hỏi xuất khẩu mỗi lần nộp).
- Entitlement Hotspot Configuration (vào WiFi của box). Phải bật capability này cho App ID trên developer.apple.com.
- Live Activity + Dynamic Island (`NSSupportsLiveActivities`, widget extension `tw.geopix.procapture.widgets`), cùng version/build với app.
- Không khai báo background mode nào chưa dùng (tránh bị từ chối 2.5.4).
- Chế độ demo dựng sẵn ("Try the demo box") để App Review dùng thử không cần phần cứng (Guideline 2.1).
- Icon 1024 px, màn hình khởi động tự tạo, hỗ trợ Dark Mode, Dynamic Type.

## Việc của bạn khi nộp
- Apple Developer Program, tạo App ID `tw.geopix.procapture` và `tw.geopix.procapture.widgets`, bật Hotspot Configuration.
- App Privacy trên App Store Connect: chọn "Data Not Collected".
- URL Chính sách quyền riêng tư (bắt buộc) và URL hỗ trợ.
- Ảnh chụp màn hình 6.9" (có thể lấy từ CI demo).
- Ghi chú cho App Review (dán nguyên văn):
  > Geopix controls the Geopix camera-trigger box over the box's own WiFi network. Reviewers without the hardware can tap "Try the demo box" on the first screen: every tab then runs against a built-in simulated box. The camera is only used to scan the WiFi QR code printed on the box.

## Rủi ro còn lại
- Chưa thử với box thật và máy Canon thật.
- Nếu thêm BLE chạy nền (xem BACKGROUND_LINK.md), cần thêm `NSBluetoothAlwaysUsageDescription` và giải thích trong ghi chú review.
