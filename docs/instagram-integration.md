# Tích hợp Instagram

## Kiến trúc

Workspace đăng ký `InstagramAdapter` song song với `MessengerAdapter`. Mỗi adapter có session Swift riêng. Instagram khởi chạy cùng executable Go với tham số `-provider instagram`, sử dụng socket và cơ sở dữ liệu SQLCipher riêng trong thư mục Application Support của ứng dụng. Khóa cơ sở dữ liệu được truyền qua stdin. Cookie đăng nhập được lưu trong Keychain theo provider.

Backend sử dụng `instameow` từ dependency `go.mau.fi/mautrix-meta` đã ghim trong `Backend/go.mod`. SDK cung cấp đăng nhập bằng cookie, API Direct và kết nối realtime. Backend ánh xạ dữ liệu sang hợp đồng HTTP nội bộ, xác thực tài khoản qua header `X-Account-ID` và lưu trạng thái gửi để tránh tự gửi lại khi kết quả chưa rõ. Swift cập nhật inbox và hội thoại khi revision thay đổi, đồng thời làm mới định kỳ.

## Sử dụng

Chọn Instagram ở màn hình kết nối hoặc qua nút **+** trong thanh điều hướng. Nhập các giá trị `sessionid`, `csrftoken` và `ds_user_id` vào các ô tương ứng. Ứng dụng kiểm tra dữ liệu ngay khi nhập. Ứng dụng chỉ xác thực phiên với Instagram khi bạn bấm **Đăng nhập**. Khi đổi nền tảng hoặc đóng cửa sổ kết nối, ứng dụng xóa dữ liệu tạm của biểu mẫu. Nếu phiên hết hạn, hãy dán cookie mới. Bạn có thể đăng xuất trong phần cài đặt Instagram. Không đưa cookie, cơ sở dữ liệu hoặc nhật ký phiên vào Git.

Phương thức cookie tham khảo [hướng dẫn xác thực của mautrix](https://docs.mau.fi/bridges/go/meta/authentication.html). Biểu tượng Instagram dùng glyph từ [bộ logo chính thức](https://www.usgs.gov/media/images/official-instagram-logo) được USGS lưu trữ.

## Phạm vi

Hỗ trợ inbox, yêu cầu nhắn tin, tìm người dùng, mở DM, tạo và quản lý nhóm, lịch sử phân trang, gửi văn bản, media và sticker, trả lời bằng văn bản hoặc media, reaction, sửa, thu hồi, đánh dấu đã đọc, ghim, tắt tiếng, chặn và xóa hội thoại. Xóa hội thoại nhóm cũng rời nhóm. Trạng thái đang nhập được gửi và nhận qua SDK. Media gửi tối đa 20 MB. Media biến mất chỉ hiển thị thông báo, không lưu URL để xem lại. Media CDN chỉ được tải từ các host HTTPS được cho phép.

Ảnh dán được gửi theo thứ tự trong hội thoại hiện có. Có ánh xạ hiển thị poll chỉ đọc cho kiểu dữ liệu SDK. Bộ giải mã web của SDK hiện chưa cung cấp kiểu poll này, nên poll thực tế chưa được xác minh. Có thể chuyển tiếp văn bản và media đơn có ID đính kèm tới hội thoại hiện có. Chuyển tiếp sticker, media nhiều phần, tạo hoặc bỏ phiếu, tìm GIF và khôi phục E2EE chưa được cung cấp cho Instagram. Các nút tương ứng được điều khiển bằng capability của provider. Kết nối Instagram phụ thuộc API web không chính thức và có thể thay đổi. Thư mục yêu cầu dùng truy vấn phân trang `PENDING`, cần xác nhận với tài khoản thực.

## Kiểm tra

Chạy `cd Backend && GOEXPERIMENT=jsonv2 go test -tags sqlite_fts5 -race ./...` và `GOEXPERIMENT=jsonv2 go vet -tags sqlite_fts5 ./...`. Từ thư mục gốc chạy `swift test --disable-sandbox`. Kiểm thử cục bộ xác nhận mapping, ràng buộc tài khoản, khởi động và quyền socket/database. Đăng nhập, nhận realtime và gửi media cần tài khoản Instagram thực để xác nhận đầu cuối.

Nguồn tham khảo [mautrix/meta](https://github.com/mautrix/meta) và [changelog](https://github.com/mautrix/meta/blob/main/CHANGELOG.md).
