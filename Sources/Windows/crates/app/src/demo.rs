//! Sample data for UI checks without an account: set `MESSENGER_DEMO=1` in builds with the `driver` feature.
use gpui_kit::*;
use messenger_core::model::{AuthState, Conversation, Message, MessageReaction, MessagingProfile, ProviderId, ThreadParticipant};
use messenger_store::Workspace;

pub fn is_enabled() -> bool {
    std::env::var_os("MESSENGER_DEMO").is_some()
}

/// Shows signed-in accounts without starting the helper processes.
pub fn fill(workspace: &mut Workspace, cx: &mut Context<Workspace>) {
    for provider in ProviderId::ALL {
        workspace.session(provider).clone().update(cx, |session, cx| {
            session.auth = AuthState::Ready;
            session.account_id = Some("1".into());
            session.profile = Some(MessagingProfile { name: "Người Dùng Thử".into(), ..Default::default() });
            session.threads = ["Hùng Nguyễn", "Nhóm đi Đà Lạt 🌲", "Linh", "Minh Anh"]
                .into_iter()
                .enumerate()
                .map(|(index, title)| Conversation {
                    id: index.to_string(),
                    title: title.into(),
                    snippet: "Mai 7 giờ nhé 👍".into(),
                    timestamp_text: format!("{} giờ", index + 1),
                    is_unread: index == 1,
                    unread_count: i64::from(index == 1),
                    last_activity_timestamp_ms: Some(1_700_000_000_000 - index as i64),
                    ..Default::default()
                })
                .collect();
            session.messages.insert("0".into(), messages());
            session.selected_thread_id = Some("0".into());
            session.participants =
                vec![ThreadParticipant { contact_id: "7".into(), name: "Hùng Nguyễn".into(), ..Default::default() }];
            cx.notify();
        });
    }
}

fn messages() -> Vec<Message> {
    let texts = [
        "Chào bạn 😀 mai đi cà phê không?",
        "Có chứ! Xem quán này: https://example.com/quan-ca-phe",
        "Tin nhắn dài để xem cách xuống dòng trong bong bóng: tiếng Việt có dấu ắ ằ ẳ ẵ ặ, biểu tượng ❤️ 🇻🇳 và nhiều chữ.",
        "👍",
        "Mai 7 giờ nhé 👍",
    ];
    let message = |(index, text): (usize, &str)| Message {
        id: format!("m{index}"),
        sender_name: "Hùng Nguyễn".into(),
        is_outgoing: index % 2 == 1,
        text: text.into(),
        timestamp_text: "09:41".into(),
        reactions: if index == 2 {
            vec![MessageReaction { emoji: "❤️".into(), ..Default::default() }]
        } else {
            Vec::new()
        },
        ..Default::default()
    };
    texts.into_iter().enumerate().map(message).collect()
}
