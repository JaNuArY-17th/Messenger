//! Message composer and its pickers.
mod bar;
mod emoji_picker;
mod highlight;
mod mention_list;
mod paste;
mod poll;
mod slash_list;
mod sticker_gif;
pub(crate) mod widgets;

pub use emoji_picker::EmojiPicker;

use std::collections::HashMap;
use std::ops::Range;
use std::sync::Arc;

use gpui_kit::component::input::{InputEditsEvent, InputEvent, TextareaState};
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::{Capabilities, PastedImageState, ProviderId};
use messenger_core::usecase::mentions::{
    ComposerMention, MentionCandidate, adjusted_mentions, byte_to_utf16, mention_byte_range, mention_candidates,
    utf16_len,
};
use messenger_store::{Session, SessionEvent, Settings, Workspace};

use poll::PollForm;
use sticker_gif::{GifPicker, StickerPicker};

const MAX_ROWS: usize = 5;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Picker {
    Emoji,
    Sticker,
    Gif,
    Poll,
}

/// The `@query` being typed.
struct MentionQuery {
    range: Range<usize>,
    candidates: Vec<MentionCandidate>,
    selected: usize,
}

pub struct Composer {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    thread_id: Option<String>,
    input: Entity<TextareaState>,
    /// The input's text after the last edit seen, so the next edit can be located in it.
    text: String,
    mentions: Vec<ComposerMention>,
    query: Option<MentionQuery>,
    /// Start of a query closed with Escape; it stays closed until the cursor leaves it.
    dismissed: Option<usize>,
    mention_scroll: ScrollHandle,
    /// The chat whose members were requested for suggestions.
    members_requested: Option<String>,
    /// The open picker and what gets the focus when it opens.
    picker: Option<(Picker, AnyView, FocusHandle)>,
    thumbnails: HashMap<uuid::Uuid, Arc<Image>>,
    session_subscriptions: [Subscription; 2],
    _subscriptions: [Subscription; 5],
}

impl Composer {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let input = cx.new(|cx| {
            TextareaState::new(window, cx)
                .auto_grow(1, MAX_ROWS)
                .submit_on_enter(true)
                .placeholder(tr(Key::MessagePlaceholder))
        });
        let subscriptions = [
            cx.observe_in(&workspace, window, Self::workspace_changed),
            cx.subscribe_in(&input, window, Self::on_edits),
            cx.subscribe_in(&input, window, |this, _, event, _, cx| {
                if matches!(event, InputEvent::PressEnter { shift: false, .. }) {
                    this.submit(cx);
                }
            }),
            cx.observe(&input, |this, _, cx| {
            this.update_query(cx);
            cx.notify();
        }),
            cx.observe_global_in::<Settings>(window, |this, window, cx| {
                this.input.update(cx, |input, cx| {
                    input.set_placeholder(tr(Key::MessagePlaceholder), window, cx);
                });
            }),
        ];
        let mut this = Self {
            session_subscriptions: Self::subscribe(&session, window, cx),
            workspace,
            thread_id: None,
            session,
            input,
            text: String::new(),
            mentions: Vec::new(),
            query: None,
            dismissed: None,
            mention_scroll: ScrollHandle::new(),
            members_requested: None,
            picker: None,
            thumbnails: HashMap::new(),
            _subscriptions: subscriptions,
        };
        this.session_changed(cx);
        this.reload(window, cx);
        this
    }

    fn subscribe(session: &Entity<Session>, window: &mut Window, cx: &mut Context<Self>) -> [Subscription; 2] {
        [
            cx.observe(session, |this, _, cx| this.session_changed(cx)),
            cx.subscribe_in(session, window, |this, _, event, window, cx| match event {
                SessionEvent::DraftReplaced => this.reload(window, cx),
                SessionEvent::FocusComposer => {
                    this.reload(window, cx);
                    this.focus(window, cx);
                }
                SessionEvent::Incoming { .. } => {}
            }),
        ]
    }

    fn workspace_changed(&mut self, workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) {
        let session = workspace.read(cx).active_session().clone();
        if session == self.session {
            return;
        }
        self.session_subscriptions = Self::subscribe(&session, window, cx);
        self.session = session;
        self.picker = None;
        self.session_changed(cx);
        self.reload(window, cx);
        // The session may have asked for focus before this view listened to it.
        if self.thread_id.is_some() && self.workspace.read(cx).overlay.is_none() {
            self.focus(window, cx);
        }
    }

    fn session_changed(&mut self, cx: &mut Context<Self>) {
        let session = self.session.read(cx);
        if session.selected_thread_id != self.thread_id {
            self.thread_id = session.selected_thread_id.clone();
            self.members_requested = None;
            self.picker = None;
        }
        let images = &session.pasted_images;
        self.thumbnails.retain(|id, _| images.iter().any(|image| image.id == *id));
        for image in images {
            self.thumbnails.entry(image.id).or_insert_with(|| {
                let is_png = image.mime_type == "image/png";
                let format = if is_png { ImageFormat::Png } else { ImageFormat::Jpeg };
                Arc::new(Image::from_bytes(format, image.data.to_vec()))
            });
        }
        self.update_query(cx);
        cx.notify();
    }

    pub(crate) fn focus(&self, window: &mut Window, cx: &mut Context<Self>) {
        self.input.update(cx, |input, cx| input.focus(window, cx));
    }

    /// Shows the store's draft.
    fn reload(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let session = self.session.read(cx);
        let mentions = session.draft_mentions.iter().filter_map(|mention| {
            let range = mention_byte_range(&session.draft, mention)?;
            let start = usize::try_from(mention.offset).ok()?;
            Some(ComposerMention {
                user_id: mention.user_id.clone(),
                kind: mention.kind,
                utf16_range: start..start + usize::try_from(mention.length).ok()?,
                inserted_text: session.draft[range].to_owned(),
            })
        });
        self.mentions = mentions.collect();
        self.query = None;
        if self.text == session.draft {
            return cx.notify();
        }
        self.text = session.draft.clone();
        let text = self.text.clone();
        self.input.update(cx, |input, cx| {
            let end = text.len();
            input.set_value(text, window, cx);
            input.set_selected_range(end..end, cx);
        });
        cx.notify();
    }

    fn on_edits(
        &mut self,
        _: &Entity<TextareaState>,
        event: &InputEditsEvent,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        for (edit, after) in event.edits() {
            let after = after.to_string();
            let edited = byte_to_utf16(&self.text, edit.start_byte).zip(byte_to_utf16(&self.text, edit.old_end_byte));
            let replacement = after.get(edit.start_byte..edit.new_end_byte);
            self.mentions = match edited.zip(replacement) {
                Some(((start, end), text)) => adjusted_mentions(&self.mentions, start..end, utf16_len(text)),
                None => Vec::new(),
            };
            self.text = after;
        }
        self.store_draft(cx);
        self.update_query(cx);
        cx.notify();
    }

    fn store_draft(&self, cx: &mut Context<Self>) {
        let mentions = self.mentions.iter().map(ComposerMention::payload).collect();
        let text = self.text.clone();
        self.session.update(cx, |session, cx| session.set_draft(text, mentions, cx));
    }

    fn can_mention(&self, cx: &App) -> bool {
        let session = self.session.read(cx);
        let Some(thread) = &session.selected_thread_id else { return false };
        session.editing.is_none()
            && session.capabilities.contains(Capabilities::MENTIONS)
            && (session.provider != ProviderId::Zalo || session.is_group(thread))
    }

    fn update_query(&mut self, cx: &mut Context<Self>) {
        let input = self.input.read(cx);
        let (cursor, selection) = (input.cursor(), input.selected_range());
        // Behind the input until the pending edit event arrives, which calls this again.
        if input.text().len() != self.text.len() {
            return;
        }
        let range = (selection.is_empty() && self.can_mention(cx))
            .then(|| mention_list::query_at(&self.text, cursor, &self.mentions))
            .flatten();
        if range.as_ref().map(|range| range.start) != self.dismissed {
            self.dismissed = None;
        }
        let Some(range) = range.filter(|_| self.dismissed.is_none()) else {
            if self.query.take().is_some() {
                cx.notify();
            }
            return;
        };
        if self.members_requested != self.thread_id {
            self.members_requested = self.thread_id.clone();
            let session = self.session.clone();
            if session.read(cx).participants.is_empty() && !session.read(cx).is_loading_participants {
                cx.defer(move |cx| session.update(cx, |session, cx| session.load_participants(cx)));
            }
        }
        let session = self.session.read(cx);
        let is_group = self.thread_id.as_ref().is_some_and(|id| session.is_group(id));
        let query = &self.text[range.start + 1..range.end];
        let candidates = mention_candidates(&session.participants, is_group, query, language());
        let selected = match &self.query {
            Some(old) if old.candidates == candidates => old.selected,
            _ => 0,
        };
        self.query = (!candidates.is_empty()).then_some(MentionQuery { range, candidates, selected });
        cx.notify();
    }

    fn select_candidate(&mut self, index: usize, cx: &mut Context<Self>) {
        if let Some(query) = &mut self.query
            && query.selected != index
        {
            query.selected = index;
            cx.notify();
        }
    }

    fn move_selection(&mut self, down: bool, cx: &mut Context<Self>) {
        let Some(query) = &self.query else { return };
        let count = query.candidates.len();
        let index = (query.selected + if down { 1 } else { count - 1 }) % count;
        self.mention_scroll.scroll_to_item(index);
        self.select_candidate(index, cx);
    }

    fn insert_mention(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(query) = self.query.take() else { return };
        let Some(start) = byte_to_utf16(&self.text, query.range.start) else { return };
        let candidate = &query.candidates[query.selected];
        let token = format!("@{}", candidate.insert_display_name());
        let removed = start..start + utf16_len(&self.text[query.range.clone()]);
        let inserted = format!("{token} ");

        self.mentions = adjusted_mentions(&self.mentions, removed, utf16_len(&inserted));
        self.mentions.push(ComposerMention {
            user_id: candidate.user_id().to_owned(),
            kind: candidate.kind(),
            utf16_range: start..start + utf16_len(&token),
            inserted_text: token,
        });
        self.mentions.sort_by_key(|mention| mention.utf16_range.start);
        self.text.replace_range(query.range.clone(), &inserted);
        let (text, cursor) = (self.text.clone(), query.range.start + inserted.len());
        // `set_value` sends no edit event, so the mentions stay as computed here.
        self.input.update(cx, |input, cx| {
            input.set_value(text, window, cx);
            input.set_selected_range(cursor..cursor, cx);
            input.focus(window, cx);
        });
        self.store_draft(cx);
        cx.notify();
    }

    /// Closes the suggestions, else leaves reply or edit mode. False when there was nothing to leave.
    fn escape(&mut self, cx: &mut Context<Self>) -> bool {
        if let Some(query) = self.query.take() {
            self.dismissed = Some(query.range.start);
            cx.notify();
            return true;
        }
        let session = self.session.read(cx);
        if session.replying_to.is_none() && session.editing.is_none() {
            return false;
        }
        self.session.update(cx, |session, cx| session.cancel_compose_context(cx));
        true
    }

    fn can_send(&self, cx: &App) -> bool {
        let session = self.session.read(cx);
        if session.editing.is_some() || session.pasted_images.is_empty() {
            return !self.text.trim().is_empty();
        }
        !session.is_sending_file && session.pasted_images.iter().all(|image| image.state == PastedImageState::Ready)
    }

    fn submit(&mut self, cx: &mut Context<Self>) {
        if self.can_send(cx) {
            self.query = None;
            self.session.update(cx, |session, cx| session.send(cx));
        }
    }

    fn paste(&mut self, item: &ClipboardItem, cx: &mut Context<Self>) -> bool {
        let sources = paste::sources(item);
        if sources.is_empty() || self.session.read(cx).editing.is_some() {
            return false;
        }
        let (session, thread) = (self.session.clone(), self.thread_id.clone());
        let images = cx.background_spawn(async move { sources.into_iter().filter_map(paste::load).collect::<Vec<_>>() });
        cx.spawn(async move |_, cx| {
            let images = images.await;
            session.update(cx, |session, cx| {
                if session.selected_thread_id == thread {
                    session.add_pasted_images(images, cx);
                }
            });
        })
        .detach();
        true
    }

    fn attach_files(&mut self, cx: &mut Context<Self>) {
        let options = PathPromptOptions { files: true, directories: false, multiple: true, prompt: None };
        let chosen = cx.prompt_for_paths(options);
        let (session, thread) = (self.session.clone(), self.thread_id.clone());
        cx.spawn(async move |_, cx| {
            let Some(paths) = chosen.await.ok().and_then(Result::ok).flatten() else { return };
            session.update(cx, |session, cx| {
                if session.selected_thread_id == thread {
                    session.send_files(paths, cx);
                }
            });
        })
        .detach();
    }

    fn set_picker(&mut self, picker: Option<Picker>, window: &mut Window, cx: &mut Context<Self>) {
        let view = cx.weak_entity();
        let workspace = self.workspace.clone();
        let close = {
            let view = view.clone();
            move |window: &mut Window, cx: &mut App| {
                view.update(cx, |this, cx| {
                    this.set_picker(None, window, cx);
                    this.focus(window, cx);
                })
                .ok();
            }
        };
        self.picker = picker.map(|picker| {
            macro_rules! open {
                ($view:expr) => {{
                    let view = cx.new(|cx| $view(window, cx));
                    let focus = view.focus_handle(cx);
                    (picker, view.into(), focus)
                }};
            }
            match picker {
                Picker::Emoji => {
                    let insert = move |emoji: &str, window: &mut Window, cx: &mut App| {
                        let emoji = emoji.to_owned();
                        view.update(cx, |this, cx| {
                            this.input.update(cx, |input, cx| input.replace(emoji, window, cx));
                        })
                        .ok();
                    };
                    open!(|window: &mut Window, cx: &mut Context<_>| EmojiPicker::new(insert, window, cx))
                }
                Picker::Sticker => open!(|window: &mut Window, cx: &mut Context<_>| StickerPicker::new(workspace, close, window, cx)),
                Picker::Gif => open!(|window: &mut Window, cx: &mut Context<_>| GifPicker::new(workspace, close, window, cx)),
                Picker::Poll => open!(|window: &mut Window, cx: &mut Context<_>| PollForm::new(workspace, close, window, cx)),
            }
        });
        cx.notify();
    }
}

#[cfg(test)]
mod tests {
    use gpui_kit::{AppContext as _, TestAppContext, VisualTestContext, WindowOptions};
    use messenger_core::model::ThreadParticipant;
    use messenger_store::{Settings, Workspace};

    use super::Composer;

    #[gpui_kit::test]
    async fn typing_mentions_and_escape_reach_the_draft(cx: &mut TestAppContext) {
        cx.update(|cx| {
            gpui_kit::init(cx);
            cx.set_global(Settings::default());
            messenger_ui::init(cx);
        });
        let workspace = cx.new(Workspace::new);
        let session = workspace.read_with(cx, |workspace, _| workspace.active_session().clone());
        session.update(cx, |session, cx| {
            session.selected_thread_id = Some("1".into());
            session.participants =
                vec![ThreadParticipant { contact_id: "7".into(), name: "Hùng Nguyễn".into(), ..Default::default() }];
            cx.notify();
        });
        let opened = cx.update(|cx| {
            gpui_kit::open_window(WindowOptions::default(), cx, move |window, cx| {
                cx.new(|cx| Composer::new(workspace, window, cx))
            })
        });
        let (window, composer) = opened.await.unwrap();
        let cx = &mut VisualTestContext::from_window(window, cx);
        cx.update(|window, cx| composer.update(cx, |composer, cx| composer.focus(window, cx)));
        cx.run_until_parked();

        cx.simulate_input("chào @hu");
        cx.run_until_parked();
        composer.read_with(cx, |composer, _| assert!(composer.query.is_some()));
        cx.simulate_keystrokes("enter");
        cx.run_until_parked();
        cx.simulate_input("ơi");
        cx.run_until_parked();
        session.read_with(cx, |session, _| {
            assert_eq!(session.draft, "chào @Hùng Nguyễn ơi");
            let mention = &session.draft_mentions[0];
            assert_eq!((mention.user_id.as_str(), mention.offset, mention.length), ("7", 5, 12));
        });
        let highlights = |cx: &mut VisualTestContext| {
            cx.update(|window, cx| {
                let composer = composer.read(cx);
                super::highlight::bounds(composer.input.read(cx), &super::highlight::ranges(composer), window)
            })
        };
        let shown = highlights(cx);
        assert_eq!(shown.len(), 1);
        assert!(shown[0].size.width > gpui_kit::px(20.) && shown[0].size.height > gpui_kit::px(8.));

        cx.simulate_input(" @");
        cx.run_until_parked();
        cx.simulate_keystrokes("escape");
        cx.run_until_parked();
        composer.read_with(cx, |composer, _| assert!(composer.query.is_none()));
        cx.simulate_keystrokes("shift-enter");
        cx.run_until_parked();
        session.read_with(cx, |session, _| assert_eq!(session.draft, "chào @Hùng Nguyễn ơi @\n"));

        cx.update(|window, cx| {
            composer.update(cx, |composer, cx| composer.set_picker(Some(super::Picker::Emoji), window, cx));
        });
        cx.run_until_parked();
        cx.simulate_input("grin");
        cx.run_until_parked();
        cx.simulate_keystrokes("enter");
        cx.run_until_parked();
        session.read_with(cx, |session, _| {
            assert!(session.draft.ends_with('😀'), "{}", session.draft);
            assert_eq!(session.draft_mentions.len(), 1);
        });

        // Deleting a character of the name ends the mention.
        cx.update(|window, cx| {
            composer.update(cx, |composer, cx| {
                composer.set_picker(None, window, cx);
                composer.focus(window, cx);
                let end = "chào @Hùng Nguyễn".len();
                composer.input.update(cx, |input, cx| input.set_selected_range(end..end, cx));
            });
        });
        cx.run_until_parked();
        cx.simulate_keystrokes("backspace");
        cx.run_until_parked();
        session.read_with(cx, |session, _| assert!(session.draft_mentions.is_empty()));
        assert!(highlights(cx).is_empty());
    }
}
