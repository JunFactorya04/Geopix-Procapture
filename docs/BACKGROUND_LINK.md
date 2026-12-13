# Kết nối khi app chạy nền: phương án đề xuất

> **Cập nhật 13/12/2026:** đã chốt BLE (NimBLE) + WiFi router + SoftAP dự phòng. Đặc tả chính thức cho firmware là **BLE_HANDOFF.md**; file này giữ phần lý do.

## Kết luận

Dùng **BLE (Bluetooth Low Energy) làm kênh trạng thái chạy nền**, giữ WiFi/WebSocket làm kênh chính khi app mở.
App khai báo `bluetooth-central` trong UIBackgroundModes. Firmware ESP32 thêm một GATT service nhỏ.

## Vì sao không giữ WiFi chạy nền

- iOS không có background mode nào cho WiFi/WebSocket thường. Khoảng 30 giây sau khi app xuống nền, app bị tạm dừng và socket chết.
  App hiện đã xin thêm thời gian đó (`beginBackgroundTask`), sau đó Live Activity chuyển sang "Open Geopix to refresh".
- Lách bằng audio im lặng hay GPS chạy nền sẽ bị App Review từ chối (Guideline 2.5.4: background mode chỉ dùng đúng mục đích).
- Live Activity cập nhật qua APNs cần internet. Mạng `GEOPIX-…` không có internet nên không dùng được.

## So sánh

| Phương án | Chạy nền | Cần sửa firmware | Rủi ro App Review | Ghi chú |
|---|---|---|---|---|
| A. Hiện tại: WiFi + 30 s ân hạn | Không (chỉ 30 s) | Không | Thấp | Đã làm, phát hành được ngay |
| **B. BLE status service (đề xuất)** | Có, iOS đánh thức app mỗi khi box gửi notify | Có (nhỏ) | Thấp, đúng mục đích phụ kiện BLE | Điện thoại không cần ở lại WiFi của box, vẫn dùng 4G/5G được |
| C. Local Push Connectivity (`NEAppPushProvider`) | Có, khi còn nối WiFi `GEOPIX-…` | Có (box phải đẩy tin) | Phải xin entitlement riêng từ Apple, dành cho nhắn tin/VoIP trên mạng kín | Chỉ hiện được thông báo, không thay cho trạng thái trực tiếp; điện thoại phải ở trên WiFi của box (mất internet) |
| D. Audio/vị trí giả để giữ app sống | Có | Không | Bị từ chối | Không làm |

B thắng vì: app được iOS đánh thức hợp lệ mỗi lần có dữ liệu, Live Activity/Dynamic Island cập nhật được từ nền, iOS tự kết nối lại khi box vào tầm (kể cả sau khi app bị hệ thống đóng, nhờ State Restoration), và người dùng không phải bỏ internet di động.

## Đặc tả GATT cho firmware (bản 1)

ESP32 chạy NimBLE ở vai trò peripheral, song song với vai trò BLE hiện có (điều khiển máy ảnh). NimBLE cho phép nhiều kết nối và cả hai vai trò cùng lúc; WiFi + BLE chạy coexistence trên ESP32, dữ liệu ở đây rất nhỏ nên không ảnh hưởng.

- **Quảng bá (advertising):** tên `GEOPIX-<label>`, và **phải có UUID service** trong gói quảng bá (iOS chỉ quét nền theo UUID service). Chu kỳ 300–500 ms khi chưa nối, có thể chậm hơn khi pin yếu.
- **Service** `6E7A0001-6765-6F70-6978-000000000000` (UUID 128-bit riêng của Geopix).

| Characteristic | UUID | Thuộc tính | Nội dung |
|---|---|---|---|
| Status | `6E7A0002-6765-6F70-6978-000000000000` | Read, Notify | Khung JSON `st` rút gọn, ≤ 180 byte: `{"m":"TRAIL MODE","r":1,"n":42,"b":76,"d":3.4,"p":"Exposing 12.0"}` |
| Command | `6E7A0003-6765-6F70-6978-000000000000` | Write (with response) | Cùng khung lệnh như WebSocket, ≤ 180 byte: `{"t":"act","k":"stop"}`, `{"t":"act","k":"start"}` |
| Info | `6E7A0004-6765-6F70-6978-000000000000` | Read | `{"name":"Geopix A","fw":"2.2","label":"A"}` |

Ghi chú:
- MTU: iOS thường thương lượng 185 byte, nên mỗi khung giữ ≤ 180 byte (giới hạn hiện tại của WebSocket là 200, nên rút gọn khóa như trên).
- Notify Status: 1 lần/giây khi đang chạy; khi đứng yên chỉ gửi lúc có thay đổi (đổi mode, bắt đầu/dừng, pin giảm 5 %). Tiết kiệm pin cho cả box và điện thoại.
- Bảo mật: bật bonding với LE Secure Connections. Box hiện mã 6 số trên màn hình khi ghép lần đầu (giống bước "Phone Link" đang có), lệnh Command chỉ nhận từ thiết bị đã bond.
- Lệnh nguy hiểm (Stop) vẫn theo quy tắc chạm hai lần ở phía app.

## Chuyển qua lại giữa WiFi và BLE

Nguyên tắc: **BLE là đường luôn giữ, WiFi là đường nhanh khi có.** Cả hai dùng cùng khung JSON (≤ 180 byte), nên `BoxStore` chỉ cần thêm một lớp `BoxLink` có hai bản: WebSocket và BLE.

| Tình huống | App làm gì |
|---|---|
| Mở app, box bật WiFi, điện thoại ở WiFi box | Thử WebSocket (timeout 1.5 s). Nối được → WiFi là đường chính, BLE vẫn giữ làm dự phòng |
| Mở app, điện thoại không ở WiFi box | Chạy ngay bằng BLE (trạng thái + lệnh + đổi cài đặt). Thanh trạng thái ghi "Bluetooth" |
| App xuống nền | WebSocket chết sau ~30 s; BLE tiếp tục, Dynamic Island vẫn cập nhật |
| Quay lại app | Thử lại WebSocket ngay; được thì chuyển về WiFi, không thì ở BLE. Không bao giờ để trống kết nối |
| WiFi trên box đang tắt | Ở BLE. Việc cần WiFi (cập nhật firmware, tải danh sách cài đặt lần đầu) → app gửi qua BLE lệnh `{"t":"act","k":"wifi","v":1}`, box bật SoftAP, app tự vào mạng box bằng NEHotspotConfiguration rồi nối WebSocket |
| Mất cả hai | Hiện "Đang tìm box", iOS tự nối lại BLE khi box vào tầm |

Chi tiết:
- Danh sách cài đặt (`sections`) lớn, không gửi qua BLE. App lưu lại theo mã phiên bản `ui` trong `snap`. Qua BLE chỉ cần `st` và `cfg`; nếu `ui` đổi mà chưa có bản lưu thì app xin bật WiFi để tải.
- Box có thể tự tắt SoftAP khi không có ai nối WiFi trong N phút để tiết kiệm pin; BLE vẫn quảng bá.
- Lệnh và ack có `id` tăng dần, để khi chuyển đường giữa chừng không bị chạy lệnh hai lần.

## Phía app (sẽ làm khi firmware sẵn sàng)

- `UIBackgroundModes: bluetooth-central`, `NSBluetoothAlwaysUsageDescription`.
- `CBCentralManager` với restore identifier (State Restoration), gọi `connect` chờ sẵn cho box đã bond, nên iOS tự nối lại khi box vào tầm.
- Khi app mở và có WiFi của box: dùng WebSocket như hiện tại. Khi app xuống nền hoặc mất WiFi: chuyển sang BLE, Live Activity tiếp tục cập nhật.
- Có thể thêm nút Stop trên Live Activity (App Intent) gửi lệnh qua BLE.

## Nguồn

- Apple, Local Push Connectivity: https://developer.apple.com/documentation/networkextension/local-push-connectivity
- Apple, Core Bluetooth Background Processing: https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html
- Apple DTS về giữ kết nối WiFi cục bộ khi chạy nền: https://developer.apple.com/forums/thread/850111
