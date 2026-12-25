# Messenger cho macOS

Ứng dụng desktop native cho macOS, gom hội thoại Messenger, Instagram và Zalo vào một giao diện. Giao diện dùng SwiftUI và AppKit, kết nối dịch vụ qua backend Go chạy trên máy.

Ứng dụng là dự án độc lập, sử dụng các tích hợp không chính thức. Tính năng và khả năng kết nối có thể thay đổi khi các dịch vụ cập nhật API.

## Tải và cài đặt

1. Mở [GitHub Releases](https://github.com/JaNuArY-17th/Messenger/releases) và chọn bản phát hành Messenger mới nhất. Bản beta được đánh dấu **Pre-release**.
2. Tải `Messenger-macos.dmg` từ mục **Assets** của bản phát hành.
3. Mở DMG, kéo `Messenger.app` vào **Applications**.
4. Eject ổ đĩa Messenger rồi mở ứng dụng từ **Applications**.

Yêu cầu macOS 14 trở lên. Bản phát hành được build cho Apple Silicon và Intel.

### Khi Gatekeeper chặn mở ứng dụng

Bản phát hành được ký ad hoc và chưa được Apple notarize. macOS có thể hiện cảnh báo khi mở lần đầu. Chỉ tiếp tục nếu bạn tin tưởng bản tải từ repository này và đã kiểm tra nguồn tải.

**Bước 1.** Thử mở `Messenger.app` trong **Applications** một lần rồi đóng cảnh báo.

![Bước 1, cảnh báo Gatekeeper và nút Done](assets/gatekeeper-step-1.png)

**Bước 2.** Mở **System Settings → Privacy & Security**.

**Bước 3.** Cuộn xuống **Security**, tìm thông báo Messenger bị chặn và bấm **Open Anyway**.

![Bước 2 và 3, Privacy & Security và Open Anyway](assets/gatekeeper-step-2.png)

**Bước 4.** Bấm **Open Anyway** trong hộp xác nhận. Nhập mật khẩu hoặc dùng Touch ID nếu macOS yêu cầu.

![Bước 4, xác nhận Open Anyway](assets/gatekeeper-step-3.png)

Ảnh chụp sử dụng bản thử nghiệm mang tên **Messenger Guide Capture**. Tên hiển thị khi cài bản chính là **Messenger**.

Nếu không thấy **Open Anyway**, thử mở ứng dụng lại rồi quay về Settings. Nút này chỉ xuất hiện trong một khoảng thời gian sau lần mở bị chặn. Máy do tổ chức quản lý có thể hạn chế thao tác này; hãy liên hệ quản trị viên.

Nếu macOS báo ứng dụng bị hỏng, chứa mã độc hoặc sẽ gây hại cho máy, hãy dừng lại và tải lại từ [Releases](https://github.com/JaNuArY-17th/Messenger/releases). Không tắt Gatekeeper toàn hệ thống. Xem [hướng dẫn của Apple](https://support.apple.com/en-us/102445).

## Sử dụng

- Kết nối tài khoản từ màn hình kết nối hoặc nút **+** trên thanh điều hướng.
- Messenger dùng luồng đăng nhập của ứng dụng. Instagram có biểu mẫu nhập cookie phiên. Zalo cá nhân dùng mã QR.
- Chọn hội thoại để đọc và gửi tin. Các thao tác khả dụng tùy nền tảng và trạng thái phiên.
- Với Messenger và Instagram, cửa sổ gọi dùng trang web của nền tảng. Có thể cần đăng nhập lại trong cửa sổ gọi và bấm **Call again**. Zalo hiện chưa hỗ trợ gọi.
- Cho phép thông báo, microphone và camera khi cần dùng các tính năng tương ứng. Nhận cuộc gọi nền phụ thuộc vào phiên web và việc ứng dụng còn chạy.

Cookie và dữ liệu phiên có thể cho phép truy cập tài khoản. Không chia sẻ chúng hoặc đưa vào Git. Một số tích hợp dùng API không chính thức, vì vậy tài khoản có thể gặp hạn chế từ nhà cung cấp.

## Cập nhật

Ứng dụng kiểm tra bản mới qua Sparkle khi mở và mỗi sáu giờ. Khi có bản mới, nút tròn xanh với biểu tượng cập nhật xuất hiện phía trên avatar ở thanh điều hướng. Bấm nút để tải và cài qua Sparkle. Bạn cũng có thể chọn **Messenger → Check for Updates…**.

Sparkle xác minh chữ ký EdDSA của DMG. Vì app chưa được Apple notarize, macOS vẫn có thể yêu cầu xác nhận hoặc chặn cài đặt. Nếu cập nhật tự động không hoàn tất, tải DMG từ Releases và cài lại theo hướng dẫn ở trên.

## Build từ mã nguồn

Cần macOS 14 trở lên, Xcode có Swift 6, Go 1.26.2 và `ripgrep`. Nếu thiếu bộ emoji đã tạo sẵn, script còn cần `curl`, `python3` và `cwebp` từ gói `webp`.

```sh
./build.sh
./scripts/macos/package_dmg.sh
```

Kết quả nằm ở `build/Messenger.app` và `build/Messenger-macos.dmg`. Để build cả Apple Silicon và Intel trên máy có toolchain phù hợp

```sh
MESSENGER_UNIVERSAL_BUILD=1 ./scripts/macos/build_app.sh
./scripts/macos/package_dmg.sh
```

## Phát hành

Sau khi đẩy code lên `main`, chạy `./scripts/release/release_local.sh` trên Mac. Script kiểm tra Swift và Go, build DMG universal, tải lên bản nháp GitHub Release và gọi workflow Ubuntu để ký Sparkle rồi phát hành. Cần đăng nhập GitHub CLI và có secret `SPARKLE_PRIVATE_KEY` trong repository.

Phiên bản hiện tại là `1.0.3 (beta)`. Mỗi lần phát hành, script tự tăng số cuối. Để chọn phiên bản khác, chạy `MESSENGER_RELEASE_VERSION=1.1.0 ./scripts/release/release_local.sh`. Script cũng tự chọn số build cho Sparkle. Xem [RELEASING.md](RELEASING.md) để biết quy trình và cách theo dõi.


## Cấu trúc và tài liệu

- `Sources/MacOS/` chứa giao diện, domain và các adapter Swift.
- `Backend/` chứa backend Go và các tích hợp nền tảng.
- `scripts/` chứa các script chia theo chức năng (`macos/`, `windows/`, `release/`, `licensing/`, `verify/`).
- [Kiến trúc](docs/architecture.md) · [Instagram](docs/instagram-integration.md) · [Zalo](docs/zalo-integration.md) · [Cuộc gọi](docs/calls.md)

## Giấy phép

Mã nguồn dự án sử dụng [MIT License](LICENSE). Các thư viện và tài nguyên bên thứ ba có giấy phép riêng, được ghi trong gói ứng dụng.
