# Bản Windows

Ứng dụng Windows nằm trong `windows/`, viết bằng Rust với GPUI và GPUI Kit. Giao diện vẽ trực tiếp bằng Direct3D 11, không dùng webview. Go backend của bản macOS được giữ nguyên vai trò: chạy như tiến trình con và giao tiếp qua Unix socket.

## Cấu trúc

| Crate | Nội dung |
| --- | --- |
| `core` | Model, use case, API client, tiến trình backend, khóa và phiên đăng nhập, ngày giờ, chuỗi vi/en. Không phụ thuộc GPUI |
| `store` | `Session` cho từng nền tảng, `Workspace`, `Settings` |
| `ui` | Màu, font, icon, avatar, ảnh và emoji |
| `inbox`, `chat`, `account` | Các màn hình theo tính năng |
| `app` | Cửa sổ, bố cục, khay hệ thống, thông báo |

Tài nguyên (font, icon, emoji) dùng chung với bản macOS trong `Sources/MessengerNative/Resources`.

## Cài công cụ

Cần Go, Rust và một trình biên dịch C (SQLCipher dùng cgo).

```powershell
winget install GoLang.Go Rustlang.Rustup BrechtSanders.WinLibs.POSIX.UCRT
rustup toolchain install stable-x86_64-pc-windows-gnu --force-non-host
```

Nếu máy có Visual Studio Build Tools và Windows SDK, script build tự dùng toolchain MSVC cho phần Rust. GCC vẫn cần cho backend.

## Build

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_windows_app.ps1
```

Kết quả ở `build\windows\Messenger`, kèm bản nén `Messenger-windows-x64.zip`. Thêm `-SkipSource` để bỏ qua bước gom giấy phép và mã nguồn khi build thử. Bản phát hành phải có cả hai.

## Chạy khi phát triển

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_backend_windows.ps1
$env:MESSENGER_BACKEND_PATH = "$PWD\build\windows\MessengerBackend.exe"
$env:MESSENGER_DATA_DIR = "$env:TEMP\messenger-dev"
cd windows; cargo run -p messenger-app
```

`MESSENGER_DATA_DIR` tách dữ liệu thử khỏi dữ liệu thật trong `%LOCALAPPDATA%\MessengerNative`.

Toolchain GNU không có `fxc.exe`. Script build tự tạo bản thay thế từ `windows/tools/fxc-shim.c`; khi chạy `cargo` trực tiếp, trỏ `GPUI_FXC_PATH` tới file đó.
