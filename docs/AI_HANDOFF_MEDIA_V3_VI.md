# GeoPix Media V3 · Bàn giao cho AI phát triển iOS

## Nhiệm vụ có thể dán vào Codex hoặc Claude Code

> Đọc tài liệu này, README và ThirdParty/README.md. Kiểm tra git status và diff trước khi sửa. Nếu đã có SonyRemoteContents.swift, đừng áp patch lần nữa. Chạy ba script, sau đó build và test bằng Xcode. Mục tiêu đầu tiên là duyệt ảnh đã chụp từ trước trên thẻ khi máy đang bật, xem thumbnail, chọn JPEG hoặc RAW và nhập nguyên bản vào Media. Bảo toàn Live View, New shots, BLE hub, điều khiển chụp và các thay đổi riêng của người dùng. Không dùng JPEG review 400 KB để báo đã tải bản gốc. Không gửi lệnh ghi, xóa, format, đổi chế độ hoặc khóa thẻ. Ghi lại thao tác đầu tiên thất bại và mã trả về đã ẩn danh. Chỉ thay đổi một tầng mỗi lần, viết ca hồi quy rồi chạy lại. Báo riêng kết quả mô phỏng, build, chạy iPhone và đối chiếu file trên thẻ. Nếu thiếu thiết bị, đánh dấu chưa thử. Không tự push hoặc phát hành.

## 1. Chọn đúng đầu vào

Bản All in One dùng mã nền JunFactorya04/Geopix-Procapture tại f4f82c405b923478213ece950b76d692929403fb. Đã ghép Media V3 vào iOS/GeoPix cùng MultiCam. Mở trực tiếp dự án. Nếu port toàn bộ iOS vào đúng commit sạch khác thì dùng Patches/ios.patch một lần sau khi git apply --check thành công. Không áp thêm patch Media V2 hay V3. Tài liệu MEDIA_SONY_CANON_VI.md là ghi chú V2 lịch sử.

## 2. Từ thao tác đến mã nguồn

| Điểm vào trong GeopixProCapture | Trách nhiệm và điều kiện |
|---|---|
| Views/Media/MediaImportSheet.swift | Media → Import → Connected cameras → mở tên Sony → Memory card 1 hoặc Memory card 2 (Sony Remote). Chọn Standard PTP riêng. Canon vào thẳng nguồn đang kết nối. USB chuyển ảnh có hàng riêng khi không bị Live View giữ. |
| Model/MediaImport.swift | CardSource.camera chọn pageFactory, thumbnail, preview và original. Không gọi listCard cũ để thử Sony Remote vì sẽ đi PTP chuẩn. |
| Model/CardCatalog.swift | CardPages.next cho từng lượt mở. Ghép cặp theo storage, folder, stem và loại. Một shot có thể gồm nhiều file. Đổi thẻ phải đóng rồi mở lại nguồn. |
| Link/Cameras/PTPCardReader.swift | Dùng phiên PTP sẵn có, phân biệt remote/ với ptpcard/. Không mở session thứ hai trong khi Live View chiếm thiết bị. |
| Link/Cameras/SonyRemoteContents.swift | Đọc danh mục Sony, địa chỉ trong phiên, ảnh xem trước và khối dữ liệu gốc. |
| Link/Cameras/CanonCCAPITransport.swift | Xác định phiên bản, duyệt thư mục, GET ảnh, lấy thuộc tính và xử lý Range. |
| Link/Cameras/USBCardReader.swift, PTPUSB.swift, CanonPTPUSBTransport.swift | Tách ImageCaptureCore ở chế độ truyền ảnh khỏi PTP trong phiên điều khiển. |
| Model/CardCache.swift, MediaLibrary.swift, MediaImport.swift | Tệp tạm, xác nhận chiều dài, pending, nhập thư viện và tùy chọn Photos. |

Lưới ba cột tải theo trang. Dùng Load more khi bộ lọc chưa có kết quả. All loaded chỉ chọn phần đã nạp và đang hiển thị. Nhấn giữ để mở Preview hoặc thử lại thumbnail. Phân biệt số shot với số file khi chọn RAW + JPEG. Kiểm tra cả hai thành phần trước khi bấm Import. Retry chỉ có thể giải quyết file đang nằm trong những trang đã tải. Không xóa pending do tạm mất mạng.

## 3. Sony · chẩn đoán từ phiên đến file

Cơ sở là [alpha2go v0.3.0](https://github.com/Knallli/alpha2go/tree/02883425c9445c653b2950210187cdd1547320c2). Bản Go được tác giả thử trên α6700 firmware 2.00 qua Wi-Fi. Đọc ThirdParty/alpha2go/sonyremote.go để so sánh. Swift dùng phiên hiện có của GeoPix. Chưa chuyển phần SSH hoặc thay trình tự kết nối của app. Nếu chưa vào được Live View, xử lý kết nối trước khi sửa parser. Không suy luận khả năng của A7 IV từ α6700.

| Bước | Tham số theo thứ tự | Kiểm tra |
|---|---|---|
| 0x1001 GetDeviceInfo | rỗng | VendorExtensionID 0x11. Đọc OperationsSupported sau chuỗi UTF-16 và FunctionalMode. Cần 923B, 923C và 923D. 923E tùy chọn. |
| 0x923B | slot bắt đầu từ 1 | u32 số mục ngày rồi 8 byte mỗi mục. Nếu 0, dừng tại đây, tuyệt đối không gọi 923C cho khe đó. |
| 0x923C | cursorLo, cursorHi, 100, slot, 0 | Bắt đầu 0. Trang kế tiếp dùng created UTC mili giây của bản ghi cuối. Không cộng 1. Dừng nếu dưới 100 hoặc cursor không tăng. |
| 0x923E | contentID, packed, 1 hoặc 2 | 1 thumbnail, 2 preview. Nếu thiếu, cho phép chọn theo tên. Không tự lấy RAW để thay preview. |
| 0x923D | contentID, packed, offsetLo, offsetHi, lengthFlags | packed = slot << 24 OR (fileID AND 0xffff). Khối tối đa 4 MiB, đặt bit 31 của length ở khối cuối. Không cắt offset xuống 32 bit. |

Giải mã little-endian. Số bản ghi tại 0x90. Trong mỗi bản ghi, ID tại +4, created tại +28, modified tại +36, protect tại +64, dummy tại +68. Đọc số byte shot marks rồi bỏ đúng bấy nhiêu trước số file. Mỗi file gồm ID, độ dài và đường dẫn có NUL cuối, format, size 64 bit, UMID 32 byte và ba cờ điều kiện cho khối 8, 76, 16 byte. Vẫn phải tiêu thụ đầy đủ bản ghi dummy hoặc đã thấy. Khử lặp theo ID trong khe, giữ nhiều file cùng shot. Không tự nâng trần parser khi máy trả gói cụt.

**Mới nhất trước (bổ sung sau PR 25).** `SonyNewestFirst` cắt thời gian thành các cửa sổ nối liền nhau, dùng 923B để chọn điểm cắt, gọi 923C với cursor là mốc UTC của điểm cắt rồi đảo thứ tự. Cửa sổ cuối luôn bắt đầu từ 0 nên không sót ảnh. Trong một cửa sổ, trang kế tiếp lùi 1 ms để không mất ảnh chụp liên tiếp trùng mốc thời gian. Nếu máy từ chối cursor giữa danh sách, app quay về đọc từ cũ đến mới. Log ghi `newest first` hoặc `oldest first`.

**Mở lại thẻ (2026-12-23).** `Model/CardSession.swift` giữ danh sách, khóa Protect, bộ lọc và thumbnail của từng thẻ sau khi rời màn hình. Lần mở sau hiện lại ngay rồi liệt kê lại từ đầu ở phía sau. Ảnh chưa được liệt kê lại có `confirmed == false`: chỉ lấy thumbnail từ cache, không tải từ máy ảnh và không cho Import, vì địa chỉ cũ có thể trỏ sang file khác sau khi nối lại hoặc đổi thẻ. Sony Remote và USB tự đọc hết danh sách (`listsAll`); Standard PTP và Canon CCAPI chỉ đọc lại đến độ sâu cũ. Thumbnail đi qua `ThumbGate`, tối đa 2 yêu cầu cùng lúc, ô đã cuộn qua thì bỏ khỏi hàng đợi. Khi lưới thẻ Sony đang mở, live view chỉ còn khoảng 1 khung mỗi giây để nhường đường truyền. Máy báo bận (0x2019) thì hỏi lại một lần, không chuyển sang đọc từ cũ đến mới.

Chẩn đoán theo log CameraLog với từ khóa Sony V3. Nếu không có dòng khả năng, xem phản hồi 1001, vendor và phiên. Nếu máy báo đang đọc thẻ, chờ máy rảnh. 0x2019 trên nhóm 923B–923E dừng lượt hiện tại. Không phát lại liên tục. Nếu date entries > 0 nhưng không có trang, lấy mã phản hồi và độ dài 923C. Nếu có items nhưng files bằng 0, kiểm tra dummy, đuôi, size, đường dẫn và bộ lọc. Nếu có file nhưng ô trống, xem 923E và giải mã ảnh. Nếu cursor kẹt khi nhiều ảnh trùng thời gian, danh mục có thể thiếu. Đối chiếu qua MTP.

Phiên mới có UUID mới. Không phát lại địa chỉ remote cũ. Sau khi thay thẻ hoặc reconnect, lập lại danh sách, xác nhận đúng máy và thẻ. Khóa cache dựa trên metadata có thể trùng nếu hai thẻ giống tên, ngày và kích thước. Khi nghi ngờ hãy dùng bản tải sạch và so byte. Chưa xác minh thay thẻ nóng.

## 4. Canon · Wi-Fi và USB-C

Tham khảo [open-eos-control](https://github.com/js051/open-eos-control/tree/30d29a690cf1eef79429c2ef77363c8e1f3ec44b). Chỉ thử đường HTTP trên máy đã bật và kết nối CCAPI. Xác nhận app đã đọc được dữ liệu máy. Đừng giả định máy dùng ứng dụng Canon qua Wi-Fi thì cũng bật sẵn CCAPI.

1. GET /ccapi, tìm verNNN có GET /contents. Nếu thiếu mô tả hoặc 400, 404, 405, thử /ccapi/ver100/contents. 401 hoặc 403 cần xử lý phiên và quyền.
2. Mỗi thư mục thử ?kind=number rồi ?type=all,kind=number. Đọc pagenumber hoặc path trực tiếp. Nếu không có phân trang, GET đường dẫn. Chỉ chấp nhận URL nội dung cùng scheme, host, port. Không gửi yêu cầu sang máy khác theo URL trong danh sách.
3. Với phân trang, thử ?page=1&order=desc. Nếu 400, đọc từ trang cuối về 1 và đảo danh sách. Trạng thái sắp xếp riêng từng thư mục. Luân phiên các thư mục, loại đường dẫn trùng, kiểm tra cảnh báo. Có giới hạn độ sâu 12 và tối đa 10.000 trang mỗi thư mục.
4. ?kind=info để đọc protect, filesize, lastmodifieddate nếu có. Protect chưa rõ phải hiển thị chưa xác định. ?kind=thumbnail và ?kind=display chỉ phục vụ xem. GET path gốc để nhập. Khi nối tải phải xem Range, ETag mạnh và kích thước. Máy không hỗ trợ nối thì chấp nhận tải lại.
5. USB-C dùng cáp dữ liệu. Đóng phiên điều khiển trước khi chuyển chế độ. Chọn truyền ảnh trên Canon hoặc MTP trên Sony, mở Media trước khi dùng Live View. Kiểm tra quyền iOS, nhận thiết bị, mở session, callback catalog rồi mới đọc ảnh. Với Remote Shooting hiện có, thử PTP chuẩn riêng nếu máy cho phép. Không để hai client tranh cùng camera.

## 5. Kiểm thử và điều kiện bàn giao

```sh
python3 scripts/test_card_core.py
python3 scripts/test_card_import.py
python3 scripts/test_usb_reader.py
xcodebuild -list -project GeopixProCapture.xcodeproj
xcrun simctl list devices available
# Đổi SIM_UDID thành thiết bị có sẵn trong Xcode
xcodebuild -project GeopixProCapture.xcodeproj -scheme GeopixProCapture -destination "platform=iOS Simulator,id=SIM_UDID" test
```

Ba script cần swiftc và Python 3. Chúng biên dịch các phần Swift thật với transport mô phỏng, thay callback Apple và một số phụ thuộc. TESTS.txt ghi kết quả. Để tái tạo fixture, đặt F là đường dẫn tuyệt đối đến scripts/fixtures, đứng tại checkout alpha2go v0.3.0 và chạy `go run "$F/make_sony_v3.go" > /tmp/sony-v3.b64 && cmp /tmp/sony-v3.b64 "$F/sony-v3.b64"`. Không thêm Go vào target iOS.

Trên Mac mở Xcode 26, chọn Team phù hợp. Kiểm tra target membership file mới và chạy CardCatalogTests, SonyRemoteContentsTests, SonyPTPTests. Sửa lỗi build trước khi đánh giá kết nối. Simulator chỉ kiểm tra giao diện và logic. Chạy trên iPhone cho các ca sau.

| Ca | Dữ liệu và thao tác | Đạt khi |
|---|---|---|
| A7 IV qua Wi-Fi | Máy bật, JPEG cũ trước phiên và một RAW + JPEG. Kết nối Live View, mở Slot 1, nhấn giữ, chọn và nhập. | Có ảnh cũ. File gốc trùng byte. Ghi riêng nếu phải chuyển PTP hoặc MTP. |
| α6700 | Một khe có ảnh. Thử thẻ trống riêng khi đã tắt máy để đổi thẻ an toàn. | Không có 923C sau danh sách ngày rỗng. Không đòi máy phải có khe 2. |
| Canon CCAPI | Hai thư mục, CR3 + JPG, ảnh khóa và nhiều trang. | Đủ tên và dung lượng, không nhân đôi, không mất trang thứ hai. |
| Sony và Canon USB | Thử lần lượt từng máy. Có hai ảnh cùng tên ở hai thư mục. Đóng và mở lại màn hình. | Không nhập nhầm, không giữ phiên mồ côi. |
| Mất mạng | Ngắt Wi-Fi khi đang tải RAW, nối lại cùng máy và mở lại trang. | File dở không được báo thành công. Retry lấy đủ file. |
| Hồi quy | Thoát Media, chụp lại. Thử từ chối quyền Photos. | Live View và ảnh review vẫn hoạt động. Lỗi Photos phân biệt với lưu nội bộ. |

Đối chiếu bằng `cmp "/path/card/DSC00001.ARW" "/path/export/DSC00001.ARW"` trên Mac. Dùng file xuất nguyên bản. Ghi model, firmware, iOS, đường truyền, chế độ USB, khe, opcode hoặc HTTP status, độ dài, thời gian, số shot/file, bước đầu thất bại. Không gửi ảnh riêng tư, số serial, UMID, mật khẩu, token hoặc khóa. Không tháo thẻ khi đèn truy cập đang sáng.

Phạm vi V3 là duyệt khi phiên còn hoạt động, không cần FTP. Chưa triển khai BLE đánh thức máy, tải khi công tắc OFF, chạy liên tục khi iOS đình chỉ app hoặc toàn bộ cơ chế kết nối của Creators’ App. Trước khi phát hành binary, đưa LICENSE và NOTICE trong ThirdParty vào phần giấy phép ứng dụng.
