# Bản Windows

Ứng dụng Windows nằm trong `Sources/Windows/`, viết bằng Rust với GPUI và GPUI Kit. Giao diện vẽ trực tiếp bằng Direct3D 11, không dùng webview. Go backend của bản macOS được giữ nguyên vai trò: chạy như tiến trình con và giao tiếp qua Unix socket.

## Cấu trúc

| Crate | Nội dung |
| --- | --- |
| `core` | Model, use case, API client, tiến trình backend, khóa và phiên đăng nhập, ngày giờ, chuỗi vi/en. Không phụ thuộc GPUI |
| `store` | `Session` cho từng nền tảng, `Workspace`, `Settings` |
| `ui` | Màu, font, icon, avatar, ảnh và emoji |
| `inbox`, `chat`, `account` | Các màn hình theo tính năng |
| `app` | Cửa sổ, bố cục, khay hệ thống, thông báo |

Tài nguyên (font, icon, emoji) dùng chung với bản macOS trong `Sources/MacOS/Resources`, gồm variable font `Fonts/GoogleSans.ttf` (họ font `"Google Sans"`) và các icon SVG trong `Icons/` (kể cả `download-minimalistic.svg`).

## Đồng bộ tính năng mới với bản macOS

- **Backend Windows**: giữ các guard `errBrowserLoginWindows` cho `cookie-import --from-browser` (chỉ Firefox), `cookie-import --login`, `instagram-cookie-login`, và `cookie-import --from-default-browser`; dùng `database.FileURI` cho SQLite URI trên Windows kết hợp `_busy_timeout=5000`, `ConfigureConnection`, `SecureSidecars`, `ZeroKey`.
- **API client (`Sources/Windows/crates/core`)**: bổ sung `media_preview` (`?variant=preview`), `media_storage_stats` (`GET /v1/media/storage-stats`), `clear_media_storage` (`POST /v1/media/storage-clear`), và các API lệnh nhanh Zalo (`quick_messages`, `quick_replies`, `save_quick_reply`, `delete_quick_reply`).
- **Custom accent color**: thêm `AccentTheme::Custom` với hỗ trợ mã màu `#RRGGBB`, `last_custom_accent_hex`, và `recent_accent_colors` trong `Settings`.

## Cài công cụ

Cần Go, Rust và một trình biên dịch C (SQLCipher dùng cgo).

```powershell
winget install GoLang.Go Rustlang.Rustup BrechtSanders.WinLibs.POSIX.UCRT
rustup toolchain install stable-x86_64-pc-windows-gnu --force-non-host
```

Nếu máy có Visual Studio Build Tools và Windows SDK, script build tự dùng toolchain MSVC cho phần Rust. GCC vẫn cần cho backend.

## Build

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows\build_windows_app.ps1
```

Kết quả ở `build\windows\Messenger`, kèm bản nén `Messenger-windows-x64.zip`. Thêm `-SkipSource` để bỏ qua bước gom giấy phép và mã nguồn khi build thử. Bản phát hành phải có cả hai.

## Chạy khi phát triển

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows\build_backend_windows.ps1
$env:MESSENGER_BACKEND_PATH = "$PWD\build\windows\MessengerBackend.exe"
$env:MESSENGER_DATA_DIR = "$env:TEMP\messenger-dev"
cd Sources/Windows; cargo run -p messenger-app
```

`MESSENGER_DATA_DIR` tách dữ liệu thử khỏi dữ liệu thật trong `%LOCALAPPDATA%\MessengerNative`.

Toolchain GNU không có `fxc.exe`. Script build tự tạo bản thay thế từ `Sources/Windows/tools/fxc-shim.c`; khi chạy `cargo` trực tiếp, trỏ `GPUI_FXC_PATH` tới file đó.
