# Checklist chuyển MessengerNative sang backend cục bộ

## Phạm vi của bản chuyển đổi

- [ ] Thay toàn bộ engine WebKit trong **một lần chuyển đổi**. Bản `.app` mới chạy mọi luồng bằng giao diện native và backend cục bộ, kể cả đăng nhập, khôi phục E2EE, media, tìm kiếm và gọi thoại/video.
- [ ] Đóng gói SwiftUI, Go helper và các thư viện runtime trong cùng `MessengerNative.app`. App tự khởi động và dừng helper. Dữ liệu ghi vào Application Support, Cache và Keychain. Người dùng chỉ cài một app. Backend kết nối trực tiếp tới Messenger qua mạng.
- [ ] Đặt tiêu chí phát hành: không `WKWebView`, DOM, JavaScript injection, trình duyệt cho luồng sản phẩm, fallback web, Matrix homeserver, Docker, dịch vụ riêng hoặc runtime phải cài thêm.

## Backend Messenger và tính năng bắt buộc

- [ ] Ghim phiên bản `mautrix-meta`, `mautrix-go` và `whatsmeow` cùng checksum và toolchain. Dùng v26.11 (`v0.2611.0`) làm mốc đánh giá ban đầu. Ghi lại các sửa đổi cần duy trì khi cập nhật upstream. [Releases](https://github.com/mautrix/meta/releases)
- [ ] Dựng executable Go khởi tạo `bridgev2` với `MetaConnector` và adapter cục bộ. Chứng minh adapter có thể tạo và duy trì mappings hội thoại, tin nhắn, người gửi, reply/reaction và media trong SQLite. Bao phủ `MatrixConnector`, `MatrixAPI` và bot intent mà core cần, gồm đường backfill. Giữ các kiểu Matrix cần thiết trong nội bộ Go. [Khởi tạo bridge](https://github.com/mautrix/go/blob/main/bridgev2/bridge.go) · [Interface phía Matrix](https://github.com/mautrix/go/blob/main/bridgev2/matrixinterface.go)
- [ ] Kiểm chứng live trên tài khoản thử nghiệm rằng adapter hoạt động khi tiến trình homeserver vắng mặt. Nếu interface không đủ, sửa phần core tối thiểu để cung cấp các hành vi cần thiết và giữ nguyên API local hướng về Swift. Khả năng tái sử dụng luồng Meta và E2EE qua adapter vẫn cần được xác nhận.
- [ ] Đối chiếu từng tính năng trong [`BridgeCommand.swift`](../Sources/MessengerNative/Integration/MessengerWeb/Bridge/BridgeCommand.swift), các view và hành vi thực tế của engine. Với tính năng bắt buộc chưa có backend native, đóng mục đó bằng khả năng chạy thực tế trước khi phát hành.
- [ ] Chứng minh sớm ba luồng có thể chặn phát hành: **đăng nhập native gồm 2FA hoặc challenge được hỗ trợ, khôi phục E2EE bằng PIN, và gọi thoại/video**. Nút gọi hiện đi qua `startCall` của trang. Kiểm chứng đầu cuối truyền và nhận audio/video, thiết bị, quyền mic/camera, trạng thái cuộc gọi và kết thúc cuộc gọi. Changelogs về tin nhắn hoặc tệp video không xác nhận hỗ trợ cuộc gọi. [Tính năng bridge Messenger](https://matrix.org/ecosystem/bridges/facebook_messenger/) · [Engine hiện tại](../Sources/MessengerNative/Platform/WebKit/MessengerWebEngine.swift)

## API cục bộ, lưu trữ và đồng bộ

- [ ] Dùng API có phiên bản qua Unix socket trong thư mục riêng của app. Giới hạn quyền socket và xác thực phiên Swift–helper. Khai báo request/response với request ID, định danh tài khoản, lỗi có kiểu và timeout. Chốt contract để Swift không cần hiểu Matrix, MQTT hoặc chi tiết E2EE.
- [ ] Cung cấp các nhóm API cho phiên và challenge đăng nhập, inbox và folder, lịch sử phân trang, tìm kiếm và mở chat mới, ghi tin và thao tác chat, media, cuộc gọi và trạng thái đồng bộ. Truyền file theo luồng hoặc bằng staging file có kiểm soát để tránh base64 qua IPC.
- [ ] Helper là chủ sở hữu dữ liệu SQLite. Dùng khóa theo tài khoản, hội thoại và ID tin ổn định. Lưu cursor sync, mappings, outbox và trạng thái backfill. Dùng transaction cho thay đổi dữ liệu cùng sự kiện tương ứng, quản lý schema upgrade, giới hạn cache và cách khôi phục nhất quán sau crash.
- [ ] API đọc trả kết quả đã cache cho inbox, search local và lịch sử. Dùng keyset cursor, thứ tự ổn định và trạng thái rõ cho còn lịch sử offline, cần tải thêm từ mạng hoặc đã hết dữ liệu upstream. Khi backfill chạy nền, gộp kết quả vào hội thoại và giữ vị trí cuộn.
- [ ] API ghi nhận `threadID`, `clientRequestID` và ID tin đích khi cần. Ghi outbox trước khi trả `đang gửi`, sau đó chuyển sang `đã gửi`, `thất bại` hoặc `chờ đối soát`. Dùng trạng thái từ Messenger để đối soát và chống trùng. Khi kết quả lần gửi trước chưa rõ, chỉ tự gửi lại nếu upstream có cơ chế idempotency phù hợp hoặc đã xác định được lần trước chưa gửi.
- [ ] Phát delta theo số thứ tự sau khi commit. Khi Swift kết nối lại, tiếp tục từ cursor đã nhận hoặc lấy snapshot mới nếu mất đoạn sự kiện. Gộp thay đổi theo hội thoại, phân biệt tin tự gửi từ thiết bị khác, loại trùng khi sync hoặc backfill phát lại.
- [ ] Helper quản lý startup, reconnect có backoff, thay đổi mạng, sleep/wake và dừng có kiểm soát. Swift reconnect sau khi helper crash, hiển thị trạng thái rõ và giữ dữ liệu cache. `swift test` khởi chạy fake helper, xác nhận đóng pipe/dừng process cũ rồi chạy process mới; helper thật đã smoke test endpoint health. Kiểm tra thoát app dọn tiến trình con, mở lại phục hồi outbox và không chạy hai helper ghi cùng DB trong nghiệm thu app thực tế.

## Phiên, E2EE và dữ liệu từ bản cũ

- [ ] Dùng giao diện native cho đăng nhập, 2FA, chuyển tài khoản, phiên hết hạn, đăng xuất và đăng nhập lại. Tích hợp các phương thức khôi phục đang hiện trong UI theo khả năng thực tế của backend. Các flow bắt buộc cần chạy được bằng luồng native trước khi phát hành.
- [ ] Tách trạng thái đăng nhập, kết nối E2EE và backfill. Kiểm tra PIN đúng/sai, bỏ qua, nhập lại sau, khởi động lại trong lúc tải lịch sử, tin chưa giải mã và lịch sử chưa khả dụng. Giữ luồng nhập PIN native hiện tại, gồm che số và tự gửi đủ sáu số khi flow yêu cầu.
- [ ] Lưu bí mật phiên trong Keychain và bảo vệ kho thiết bị E2EE cùng dữ liệu local. Loại token, PIN và nội dung tin khỏi log chẩn đoán. Xác nhận chuyển tài khoản, đăng xuất và xóa dữ liệu thao tác đúng phạm vi tài khoản.
- [ ] Xác định dữ liệu bản cũ có thể mang sang, gồm preferences và dữ liệu native có định dạng ổn định. Nếu phiên WebKit hoặc thiết bị E2EE không tương thích, dùng đăng nhập native lại và khôi phục lịch sử từ upstream. Thử nâng cấp trên bản sao dữ liệu trước khi phát hành, gồm hủy giữa chừng và mở lại app.

## Chuyển toàn bộ SwiftUI và gỡ engine cũ

- [ ] Đổi `MessengerStore` và các view đang gọi `store.engine` sang client API async và luồng delta. View giữ trạng thái lựa chọn, draft và cuộn. Các tác vụ DB, giải mã, media và network chạy ngoài main actor, chỉ áp kết quả còn khớp với tài khoản và hội thoại hiện tại.
- [ ] Kiểm tra inbox và folder, unread và read receipts, mute, thông tin hội thoại, nhóm, tìm kiếm người/hội thoại, mở chat mới, menu bar, notifications và mở đúng chat từ thông báo.
- [ ] Kiểm tra composer, gửi text/emoji, reply, hủy reply, quick reaction, reaction, gửi và nhận tệp, ảnh, video, preview, tải file và thông tin trạng thái gửi. Thử cả hội thoại thường và E2EE. Giữ trạng thái scroll và draft khi chuyển nhanh giữa các chat.
- [ ] Chuyển luồng lấy avatar, hình ảnh và đính kèm sang helper. Xóa phụ thuộc cookie hoặc header lấy từ WebKit trong cache media. Cập nhật Settings để các nút sync, xóa phiên và chẩn đoán điều khiển helper, đồng thời xử lý các tùy chọn chỉ phục vụ engine cũ.
- [ ] Gỡ `Platform/WebKit`, `Integration/MessengerWeb`, `WebEngineHostView`, bridge Swift/JS, CSS/DOM resources và script lấy cookie trình duyệt. Dọn resource entries trong `Package.swift`, các bước copy trong `scripts/build_app.sh`, tests chỉ phục vụ DOM và tài liệu vận hành cũ. Giữ lại hoặc viết lại các test hành vi còn áp dụng cho native.
- [ ] Kiểm tra source, dependency graph, binary linkage, resources và tiến trình lúc chạy. Xác nhận không còn import hoặc gọi WebKit, `evaluateJavaScript`, DOM selectors, bridge assets, script nhập cookie, WebKit WebContent process thuộc app hoặc đường mở Messenger web để hoàn thành thao tác nội bộ.

## Đóng gói, kiểm thử và phát hành một lần

- [ ] Build Go helper cho kiến trúc đích, với Apple Silicon là mốc đầu và Intel nếu bản phát hành cam kết hỗ trợ. Đặt executable ở `Contents/Helpers`, resolve theo app bundle, ghi dữ liệu ngoài bundle và cập nhật quyền mic/camera ở tiến trình thực sự yêu cầu quyền. Kiểm tra app chạy từ `/Applications`, khi đổi tên hoặc di chuyển bundle.
- [ ] Cập nhật CI và build script để tạo đúng một `.app`. Ký executable/helper trước khi ký app, xác minh nested signatures và phát hành bản Developer ID có hardened runtime, notarization và stapling khi phân phối ngoài App Store. Chạy thử trên máy sạch không có Go, Python, Docker hoặc homeserver. [Apple Developer](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [ ] Rà điều kiện phân phối theo cách liên kết và đóng gói thực tế. Repo app đang dùng MIT còn helper dự kiến dùng mã `mautrix-meta` có AGPL. Chốt cách cung cấp license notices và mã nguồn tương ứng trước khi gửi bản build cho người khác. [LICENSE của repo](../LICENSE) · [LICENSE của mautrix-meta](https://github.com/mautrix/meta/blob/v0.2611.0/LICENSE)
- [ ] Chạy nghiệm thu thật trên `.app` đã ký. Bao phủ cài mới, nâng cấp, mở inbox và lịch sử cache khi offline, chuyển chat lúc đang gửi, ngắt mạng ngay sau gửi, crash helper, sleep/wake, đổi tài khoản, PIN/backfill, media lớn và cuộc gọi. Đối chiếu các tin có mã riêng với một client Messenger khác để kiểm tra trùng hoặc thiếu.
- [ ] Đo với bản cũ trên cùng máy và bộ dữ liệu. Mục tiêu ban đầu cho p95 là mở chat đã cache <= 150 ms từ click đến render và phản hồi bấm gửi <= 100 ms từ thao tác đến trạng thái `đang gửi` trên UI. Đo thời điểm backend lưu outbox và thời điểm Messenger xác nhận riêng. Kiểm tra cuộn khi đang backfill/media bằng Instruments, ghi nhận giật khung hình, CPU và RAM.
- [ ] Phát hành **một bản thay thế hoàn chỉnh** khi tất cả tính năng bắt buộc, kiểm tra không DOM và nghiệm thu bundle đã đạt. Lưu bản phát hành trước và bản sao dữ liệu trước nâng cấp để có thể khôi phục ở cấp bản phát hành nếu cần. Không nhúng engine dự phòng vào `.app` mới.
