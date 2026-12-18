# Zalo cá nhân

Ứng dụng dùng [zcago v0.3.0](https://pkg.go.dev/github.com/amrakk/zcago) để đăng nhập QR và kết nối Zalo cá nhân. Đây là API không chính thức. Tài khoản có thể bị khóa. Zalo Web chỉ hỗ trợ một listener web cho mỗi tài khoản và mở Zalo Web có thể ngắt kết nối của ứng dụng.

Backend Zalo chạy riêng qua Unix socket. Phiên QR, lịch sử đã đồng bộ và trạng thái gửi được lưu trong cơ sở dữ liệu SQLCipher ở thư mục hỗ trợ ứng dụng `Zalo`. Đăng xuất xóa phiên lưu. Tin nhắn và danh bạ được phân tách theo tài khoản.

Hiện hỗ trợ hội thoại cá nhân và nhóm, tìm bạn bè để bắt đầu chat, gửi văn bản và trả lời tin văn bản, nhận tin nhắn, xem ảnh khi URL CDN nằm trong danh sách cho phép, ghim và tắt thông báo. Đánh dấu đã đọc trong ứng dụng được lưu cục bộ.

Khi kết nối, ứng dụng nạp tin gần nhất của các hội thoại qua API `preloadconvers/get-last-msgs`. Lớp gọi này dựa trên [mã tham khảo zca-js](https://github.com/softtyos/zca-js/blob/main/src/apis/chat/preloadConversations.ts) vì zcago chưa cung cấp hàm tương ứng. Đây là API không chính thức, cần xác minh lại trên tài khoản thực khi Zalo thay đổi.

Lịch sử cũ được lấy qua listener khi cần cuộn lên. Mỗi lượt tải tối đa 20 trang của loại hội thoại tương ứng. Zalo có thể giới hạn lịch sử trả về. Nếu nhóm thiếu ảnh, ứng dụng xếp tối đa ba ảnh thành viên và dùng chữ cái khi thiếu ảnh.

`zcago` v0.3.0 còn để phần gửi attachment trong `SendMessage` chưa triển khai. Giao diện chưa bật gửi ảnh, video, reaction hoặc quản lý nhóm. Khi không xác nhận được việc gửi, ứng dụng hiển thị mục cần kiểm tra để tránh gửi trùng.

Chạy kiểm thử từ thư mục gốc

```sh
(cd Backend && GOEXPERIMENT=jsonv2 go test -tags sqlite_fts5 ./...)
swift test --disable-sandbox
```

Đăng nhập QR, đồng bộ và gửi tin thực tế cần xác nhận bằng tài khoản Zalo. Kiểm thử tự động không xác nhận các luồng đó trên máy chủ Zalo.

## Chẩn đoán đồng bộ

Backend nạp tin gần nhất qua HTTP ngay khi khôi phục phiên, độc lập với kết nối WebSocket. WebSocket dùng kết nối riêng cho từng lần thử và tải lịch sử theo yêu cầu. Khi Zalo báo trùng kết nối hoặc ngắt phiên, backend dừng kết nối đó để tránh tranh phiên.

Endpoint `GET /v1/zalo/status` yêu cầu header `X-Account-ID` của phiên hiện tại. Trường `diagnostics` chứa số tin nhận, giải mã, lưu mới, trùng, bị từ chối và lỗi lưu theo nguồn. Lỗi listener chỉ ghi loại lỗi, bước xử lý, tên trường nằm trong danh sách cho phép và mã đóng kết nối. Log không chứa cookie, khóa hoặc nội dung tin.

Khi thấy `preload_error`, kiểm tra `diagnostics.preloadError` và bộ đếm của nguồn `preload`. Giá trị `empty_unconfirmed` cho biết phản hồi chưa có tin để xác nhận đồng bộ. Ứng dụng giữ dữ liệu đã lưu và tự thử lại. Có thể dùng chức năng đồng bộ lại để yêu cầu nạp ngay.

Kiểm tra thực tế cần một phiên Zalo hợp lệ. Đối chiếu các chat gần nhất với điện thoại, nhận một tin mới và kiểm tra sau khi kết nối lại. Việc kiểm thử bằng dữ liệu mẫu và kiểm tra khởi động backend chưa xác nhận được giao thức trên tài khoản thực.

## Đồng bộ và xác nhận từ điện thoại

Ứng dụng dùng bản [zcago v0.3.0 được điều chỉnh tại chỗ](../Backend/third_party/zcago/LOCAL_CHANGES.md). Bản này truyền HTTP client và cookie phiên vào WebSocket, chuẩn hóa ID dạng số và chuyển tiếp sự kiện đồng bộ. Cookie chỉ được gửi đến các máy chủ Zalo trong danh sách cho phép. Kết nối chuyển hướng bị từ chối.

Backend đọc thêm ảnh chụp hội thoại trong phản hồi preload và bổ sung tin nhóm từ dịch vụ cloud. Khi WebSocket sẵn sàng, ứng dụng có nút **Sync messages from phone…** trong phần cài đặt Zalo và màn hình danh sách trống. Nút mở hộp xác nhận trước khi gửi yêu cầu tới điện thoại. Người dùng tiếp tục xác nhận trong Zalo trên điện thoại. Hủy, từ chối, hết hạn và mất kết nối được hiển thị riêng.

Khóa RSA chỉ tồn tại trong bộ nhớ trong thời gian yêu cầu. Tệp sao lưu được kiểm tra kích thước, checksum khi có, giải mã trong thư mục tạm riêng và xóa khi kết thúc. Backend chỉ nhập các hội thoại có ID được đối chiếu qua Zalo và bảng SQLite có đủ cột tin nhắn cần thiết. Tệp không nhận diện được được bỏ qua và báo đồng bộ một phần. Cấu trúc sao lưu thực tế có thể khác theo phiên bản Zalo.

Kiểm thử cục bộ dùng dữ liệu giả lập và WebSocket cục bộ. Cần xác nhận trên tài khoản và điện thoại thật để kiểm tra danh sách hội thoại, tin mới, lịch sử, định dạng sao lưu và kết nối lại.

## Phân trang và ảnh

Listener xử lý riêng phản hồi 510 và 511, kể cả khi lô rỗng. Ứng dụng chỉ đánh dấu hết lịch sử khi máy chủ trả cờ hết trang. Con trỏ lặp hoặc lô lỗi được giữ ở trạng thái có thể thử lại. Con trỏ ban đầu và cấu trúc phản hồi tham khảo [zca-js](https://www.npmjs.com/package/@softtynet/zca-js) và cần kiểm chứng trên phiên thật.

Ảnh sử dụng URL CDN HTTPS được cho phép từ nội dung tin nhắn. Khi ảnh gốc lỗi, ứng dụng thử ảnh xem trước nếu có. Dữ liệu đã lưu được bổ sung ảnh khi metadata còn URL hợp lệ. Tin thiếu URL cần được đồng bộ lại từ máy chủ hoặc điện thoại.
