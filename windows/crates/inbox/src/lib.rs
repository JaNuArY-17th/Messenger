//! Navigation rail, inbox lists, quick switcher and new-chat dialog.
mod header;
mod inbox_pane;
mod matching;
mod menu;
mod nav_rail;
mod new_chat;
mod quick_switcher;
mod row_view;
mod rows;
mod style;

pub use inbox_pane::{InboxEvent, InboxPane};
pub use nav_rail::NavRail;
pub use new_chat::NewChatDialog;
pub use quick_switcher::QuickSwitcher;
