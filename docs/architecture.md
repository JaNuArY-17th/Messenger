# Kiến trúc MessengerNative

Ứng dụng macOS dùng SwiftUI trong một Swift target. Workspace hiển thị inbox chung và màn hình riêng cho từng nền tảng. Messenger và Instagram có adapter riêng. Zalo mới có định danh để mở rộng. Xem [tích hợp Instagram](instagram-integration.md).

## Cấu trúc Swift

```text
Sources/MessengerNative/
  App/
    MessengerNativeApp.swift       Điểm vào, cửa sổ, lệnh và vòng đời
    MenuBar/                       Giao diện thanh menu
  Application/
    Workspace/
      WorkspaceStore.swift         Đăng ký adapter, điều hướng và inbox chung
      MessagingProvider.swift      Hợp đồng adapter
      MessagingSession.swift       Hợp đồng trạng thái và thao tác giao diện
      Session/                     Hợp đồng theo Account, Inbox, Conversation,
                                   Composer, Media và Search
      WorkspaceStore+*.swift       Giao diện trạng thái cho các feature
    Settings/                      Tùy chọn chung của workspace
  Domain/
    Models/                        Hội thoại, tin nhắn, media và hồ sơ
    Workspace/                     ID theo tài khoản, quyền năng và sắp xếp inbox
    UseCases/                      Thuật toán độc lập với SwiftUI
  Features/
    Shell/                         Bố cục cửa sổ
    Inbox/                         Điều hướng, danh sách theo nền tảng
      Unified/                     Inbox chung
    Conversation/
      Messages/                    Danh sách, bubble và cuộn tin
      Composer/                    Soạn tin, emoji và poll
      Media/                       Bộ chọn và xem ảnh
      Details/                     Thông tin hội thoại và chuyển tiếp
    Search/                        Tìm kiếm và tạo hội thoại
    Settings/                      Cài đặt chung và chọn nền tảng
  Providers/
    Messenger/
      Adapter/                     Kết nối workspace với MessengerStore
      Authentication/              Đăng nhập và khôi phục E2EE
      Backend/                     HTTP API, DTO, tiến trình Go, credentials
      Mapping/                     Quy tắc URL và media của Messenger
      Settings/                    Chẩn đoán và quản lý phiên Messenger
      Store/                       Service và trạng thái theo tính năng
        Auth/ Session/ Inbox/ Conversation/ Composer/ Media/
  DesignSystem/                    Thành phần, màu sắc, icon và font dùng chung
  Infrastructure/                  Unix HTTP, cache, thông báo, tài nguyên, metrics
  Resources/                       Tài nguyên SwiftPM
```

`WorkspaceStore` điều phối giao diện chung. `MessengerStore` tiếp tục giữ trạng thái và vòng đời task của Messenger trên MainActor. Các giao diện session hiện chia theo trách nhiệm để kết nối UI hiện có. Adapter mới cần cung cấp các hợp đồng này, gồm cả trạng thái cho tính năng chưa hỗ trợ. Khi mở rộng đáng kể số nền tảng, có thể tách tiếp các hợp đồng tính năng thành phần tùy chọn.

## Định danh và điều hướng

ID hội thoại trong một nền tảng có thể trùng với ID của nền tảng khác. `WorkspaceConversationID` gồm nền tảng, ID tài khoản và ID hội thoại. Workspace hỗ trợ một tài khoản mỗi nền tảng. Khi mở hội thoại, workspace kiểm tra tài khoản còn hiện hành rồi chuyển thao tác tới đúng session.

Inbox chung sắp xếp các hội thoại đã tải theo thời gian hoạt động, hỗ trợ tìm kiếm và lọc chưa đọc trên dữ liệu đã tải. Màn hình riêng của nền tảng dùng lại bố cục hội thoại và giữ bộ lọc thư mục của nền tảng. Khi quay lại inbox chung, bộ lọc thư mục của session được đưa về danh sách chat. Các quyền năng của adapter điều khiển những thao tác như gửi media, sửa, thu hồi và poll.

## Luồng Messenger

```text
SwiftUI → WorkspaceStore → MessagingSession → MessengerStore
        → BackendAPIClient → UnixHTTPTransport → Unix socket
        → Go router → handler → Messenger / SQLite
        ← JSON hoặc sự kiện đồng bộ
```

Go dùng một package, chia handler, lịch sử và lưu đồng bộ theo trách nhiệm. Các transaction và khóa đồng bộ vẫn nằm trong package đó. Swift gửi ID tài khoản cùng yêu cầu; backend kiểm tra phạm vi tài khoản.

## Đặt mã mới

- Đặt view chỉ phục vụ một tính năng trong thư mục feature tương ứng. Thành phần dùng ở nhiều feature đặt trong `DesignSystem`.
- Đặt trạng thái và thao tác chung trong `Application`, thuật toán thuần trong `Domain`. Giữ API HTTP và quy tắc riêng của nền tảng trong `Providers/<Tên>/`.
- Thêm nền tảng bằng cách bổ sung ID, triển khai `MessagingProvider` và `MessagingSession`, rồi đăng ký adapter tại điểm khởi tạo workspace. Cung cấp ID tài khoản ổn định, danh sách inbox, màn hình đăng nhập và các quyền năng thực sự hỗ trợ. Đăng ký callback mở hội thoại từ thông báo nếu nền tảng có thông báo.
- Giữ URL media, liên kết hồ sơ và cài đặt riêng trong adapter. Các view chung lấy chúng qua workspace.
- Thêm endpoint Messenger trong extension `BackendAPIClient` theo nhóm và DTO HTTP trong `BackendModels` tương ứng.
- Thêm kiểm thử Swift trong `Tests/MessengerNativeTests`. CI chạy Swift tests, Go race tests, vet và kiểm tra bundle.

## Backend Go

Xem [kiến trúc Go backend](go-backend-architecture.md) để biết cách tổ chức package và thêm provider.
