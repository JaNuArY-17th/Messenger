# Hot reload SwiftUI với InjectionIII

Cài InjectionIII vào `/Applications`, chọn Xcode làm bộ công cụ phát triển và cài Go như khi build bản native. Thoát MessengerNative và Messenger Dev trước khi chạy lệnh sau từ thư mục gốc của repo.

```sh
./scripts/build_app.sh --injection
```

Script build Swift bằng Xcode, đóng gói backend native và mở `build/injection/Messenger Dev.app`. InjectionIII chạy ở chế độ standalone. Bản Dev có phiên đăng nhập và cơ sở dữ liệu riêng trong `~/Library/Application Support/MessengerNative Dev`. Dùng script này mỗi lần mở Dev để InjectionIII nhận đúng đường dẫn mã nguồn và log Xcode.

Sửa và lưu phần `body` của một SwiftUI view trong `Sources/MessengerNative`. Kiểm tra kết quả bằng lệnh sau.

```sh
tail -f build/injection/injection.log
```

Khi thêm view mới, khai báo observer trong view để SwiftUI cập nhật ngay sau khi nạp code.

```swift
#if DEBUG && INJECTION
@ObservedObject var injection = InjectionObserver.shared
#endif
```

Nếu đổi thuộc tính lưu trữ, chữ ký hàm, tài nguyên, package hoặc backend Go, hãy thoát app và chạy lại script. Bản release dùng `./scripts/build_app.sh` và không nạp InjectionIII.
