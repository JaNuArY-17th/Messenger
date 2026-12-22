# Messenger và Instagram Calls

Ứng dụng mở giao diện web chính thức trong cửa sổ WKWebView riêng. Chat, lịch sử và đồng bộ tin nhắn tiếp tục dùng các provider native hiện có. Zalo chưa có chức năng gọi.

## Thiết lập

1. Kết nối tài khoản Messenger hoặc Instagram trong ứng dụng. Phiên gọi thử khôi phục cookie từ Keychain vào kho WebKit riêng của tài khoản.
2. Nếu Meta yêu cầu xác minh, mở cửa sổ **Sign in** và đăng nhập đúng tài khoản. Sau khi xác minh, bấm **Call again** để gọi người đã chọn.
3. Cho phép thông báo macOS để nhận lời mời khi ứng dụng chạy nền. Quyền microphone và camera được hỏi khi tham gia cuộc gọi.
4. Dùng nút điện thoại hoặc video trên thanh tiêu đề chat để mở cuộc gọi. Khi phát hiện lời mời, cửa sổ gọi hiển thị nút nhận và từ chối. Có thể mở lại cửa sổ từ menu Calls.

## Cấu trúc

- \`Domain/Calls\` chứa loại cuộc gọi, đích hội thoại và trạng thái.
- \`Application/Calls\` quản lý phiên theo tài khoản và nối với workspace.
- \`Infrastructure/Calls/WebKit\` quản lý cửa sổ web, quyền media, kho dữ liệu và đọc các nút trên trang.
- \`Providers/Messenger/Calls\` và \`Providers/Instagram/Calls\` xác định URL hợp lệ cho từng nền tảng.
- \`Features/Calls\` hiển thị cửa sổ và trạng thái cuộc gọi.

## Giới hạn

Trang web quyết định khả năng gọi. Việc nhận diện nút và lời mời dựa trên nhãn giao diện và hộp thoại của trang. Meta có thể thay đổi cấu trúc hoặc chặn WebView. Cửa sổ gọi dùng SwiftUI và ẩn thanh tiêu đề. Khi gọi video, mã nhận diện vùng video trên trang để hiển thị trong cửa sổ. Việc nhận diện hình từ xa và hình tự xem cần được xác minh trên tài khoản thật.

Phiên nền chỉ hoạt động khi ứng dụng còn chạy, phiên web đã đăng nhập và WebKit tiếp tục chạy trang. Không có bảo đảm nhận cuộc gọi khi máy ngủ, khóa máy hoặc ứng dụng đã thoát. Cần xác minh trên tài khoản thật cho từng nền tảng, gồm gọi hai chiều, thu nhỏ, chuyển ứng dụng, mất mạng và quyền thiết bị.

Khi đăng xuất tài khoản native, ứng dụng dừng phiên và xóa dữ liệu web tương ứng. Khi thoát ứng dụng, phiên dừng và dữ liệu đăng nhập web được giữ để mở lại sau.
