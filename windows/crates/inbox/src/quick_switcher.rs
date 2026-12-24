//! Ctrl+K: filter every conversation and jump to one from the keyboard or mouse.
use gpui_kit::component::input::{InputEvent, InputState, MoveDown, MoveUp};
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::Language;
use messenger_core::model::WorkspaceConversation;
use messenger_store::{Route, Workspace};
use messenger_ui::{Avatar, EmojiText, Palette, palette};

use crate::matching::{fold, matches};
use crate::style::*;

/// Conversations offered before anything is typed.
const RECENT: usize = 8;

pub struct QuickSwitcher {
    workspace: Entity<Workspace>,
    search: Entity<InputState>,
    results: Vec<WorkspaceConversation>,
    selected: usize,
    scroll: ScrollHandle,
    _subscriptions: [Subscription; 2],
}

impl QuickSwitcher {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let placeholder = lang(cx).pick("Chuyển đến hội thoại…", "Jump to conversation…");
        let search = cx.new(|cx| {
            let input = InputState::new(window, cx).placeholder(placeholder);
            input.focus(window, cx);
            input
        });
        let subscriptions = [
            cx.observe(&workspace, |this, _, cx| this.refresh(cx)),
            cx.subscribe(&search, |this, _, event: &InputEvent, cx| match event {
                InputEvent::Change => {
                    this.selected = 0;
                    this.scroll.scroll_to_item(0);
                    this.refresh(cx);
                }
                InputEvent::PressEnter { .. } => this.open(this.selected, cx),
                InputEvent::Focus | InputEvent::Blur => cx.notify(),
            }),
        ];
        let mut this = Self {
            workspace,
            search,
            results: Vec::new(),
            selected: 0,
            scroll: ScrollHandle::new(),
            _subscriptions: subscriptions,
        };
        this.refresh(cx);
        this
    }

    /// Rebuilds the list, keeping the highlighted conversation when new messages reorder it.
    fn refresh(&mut self, cx: &mut Context<Self>) {
        let query = self.search.read(cx).value();
        let workspace = self.workspace.read(cx);
        let route = workspace.route;
        let limit = if query.trim().is_empty() { RECENT } else { usize::MAX };
        let results: Vec<_> = workspace
            .all_conversations(cx)
            .into_iter()
            .filter(|item| match route {
                Route::Unified => true,
                Route::Provider(provider) => item.id.account.provider == provider,
            })
            .filter(|item| {
                let conversation = &item.conversation;
                matches(&fold(&format!("{}\n{}", conversation.title, conversation.snippet)), &query)
            })
            .take(limit)
            .collect();
        if self.selected > 0 {
            let highlighted = self.results.get(self.selected).map(|item| &item.id);
            self.selected = results
                .iter()
                .position(|item| Some(&item.id) == highlighted)
                .unwrap_or_else(|| self.selected.min(results.len().saturating_sub(1)));
        }
        self.results = results;
        cx.notify();
    }

    fn step(&mut self, down: bool, cx: &mut Context<Self>) {
        self.selected = step(self.selected, self.results.len(), down);
        self.scroll.scroll_to_item(self.selected);
        cx.notify();
    }

    fn open(&mut self, ix: usize, cx: &mut Context<Self>) {
        let Some(item) = self.results.get(ix).cloned() else { return };
        self.workspace.update(cx, |workspace, cx| {
            workspace.select(&item, cx);
            workspace.close_overlay(cx);
        });
    }

    fn row(&self, ix: usize, p: &Palette, cx: &mut Context<Self>) -> Stateful<Div> {
        let item = &self.results[ix];
        let thread = &item.conversation;
        let provider = item.id.account.provider;
        let workspace = self.workspace.read(cx);
        let mut avatar = Avatar::new(thread.title.clone(), px(30.))
            .url(thread.avatar_url.clone().filter(|url| !url.is_empty()))
            .members(thread.avatar_members.clone())
            .fetcher(workspace.session(provider).read(cx).media_fetcher());
        if workspace.route == Route::Unified {
            avatar = avatar.provider_mark(provider);
        }
        let snippet = thread.snippet.split_whitespace().collect::<Vec<_>>().join(" ");

        h_flex()
            .id(ElementId::Name(format!("switch:{}", item.id.storage_key()).into()))
            .role(Role::Button)
            .aria_label(thread.title.clone())
            .aria_selected(ix == self.selected)
            .flex_none()
            .w_full()
            .px(px(10.))
            .py(px(7.))
            .gap(px(10.))
            .rounded(px(12.))
            .when(ix == self.selected, |el| el.bg(p.accent.opacity(0.16)))
            // Movement, not hover: scrolling by keyboard under a resting pointer must not steal the highlight.
            .on_mouse_move(cx.listener(move |this, _, _, cx| {
                if this.selected != ix {
                    this.selected = ix;
                    cx.notify();
                }
            }))
            .on_click(cx.listener(move |this, _, _, cx| this.open(ix, cx)))
            .child(div().flex_none().child(avatar))
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .gap(px(2.))
                    .child(
                        div()
                            .truncate()
                            .text_size(px(13.5))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(EmojiText::new(thread.title.clone())),
                    )
                    .when(!snippet.is_empty(), |el| {
                        el.child(
                            div().truncate().text_size(px(12.)).text_color(p.text_muted).child(EmojiText::new(snippet)),
                        )
                    }),
            )
            .when(thread.is_unread, |el| el.child(div().flex_none().size(px(8.)).rounded_full().bg(p.accent)))
    }

    fn empty(&self, p: &Palette, lang: Language) -> Div {
        div()
            .py(px(32.))
            .text_center()
            .text_color(p.text_muted)
            .child(lang.pick("Không có hội thoại phù hợp", "No matching conversations"))
    }
}

/// Next highlighted index; stops at both ends.
fn step(selected: usize, count: usize, down: bool) -> usize {
    if down { (selected + 1).min(count.saturating_sub(1)) } else { selected.saturating_sub(1) }
}

impl Render for QuickSwitcher {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let lang = lang(cx);
        let close_label = lang.pick("Đóng", "Close");
        let close = fill_button("switcher-close", p.text.opacity(0.08), p.text_muted, &p, cx)
            .rounded(px(10.))
            .h(px(20.))
            .px(px(8.))
            .tooltip(close_label)
            .accessibility_label(close_label)
            .child(div().text_size(px(11.)).font_weight(FontWeight::SEMIBOLD).child("Esc"))
            .on_click(cx.listener(|this, _, _, cx| {
                this.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
            }));
        let label = lang.pick("Chuyển đến hội thoại", "Jump to conversation");
        let rows: Vec<_> = (0..self.results.len()).map(|ix| self.row(ix, &p, cx)).collect();

        v_flex()
            .w(px(468.))
            .p(px(16.))
            .gap(px(12.))
            .rounded(px(14.))
            .bg(p.overlay)
            .border_1()
            .border_color(p.panel_border)
            .shadow_lg()
            .text_color(p.text)
            // Ahead of the input, which would otherwise take the arrows.
            .capture_action(cx.listener(|this, _: &MoveUp, _, cx| {
                cx.stop_propagation();
                this.step(false, cx);
            }))
            .capture_action(cx.listener(|this, _: &MoveDown, _, cx| {
                cx.stop_propagation();
                this.step(true, cx);
            }))
            .child(search_field("switcher-search", &self.search, label, close, &p, window, cx))
            .child(
                v_flex()
                    .id("switcher-results")
                    .h(px(270.))
                    .gap(px(4.))
                    .overflow_y_scroll()
                    .track_scroll(&self.scroll)
                    .when(rows.is_empty(), |el| el.child(self.empty(&p, lang)))
                    .children(rows),
            )
    }
}

#[cfg(test)]
mod tests {
    use super::step;

    #[test]
    fn highlight_stops_at_the_ends() {
        assert_eq!(step(0, 3, false), 0);
        assert_eq!(step(1, 3, true), 2);
        assert_eq!(step(2, 3, true), 2);
        assert_eq!(step(0, 0, true), 0);
    }
}
