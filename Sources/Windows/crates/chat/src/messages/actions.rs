//! Commands on a message: the hover toolbar, both menus and the reaction picker.
use std::rc::Rc;

use gpui_kit::component::{
    button::{Button, ButtonVariants as _},
    h_flex,
    menu::{DropdownMenu as _, PopupMenu, PopupMenuItem},
    popover::Popover,
};
use gpui_kit::component::{Icon, IconName, Selectable as _};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_core::model::{Capabilities, Message};
use messenger_core::usecase::reactions::normalize_emoji;
use messenger_store::Overlay;
use messenger_ui::{Glyph, emoji_image, palette};

use super::bubble::row_id;
use super::policy::{self, Command, QUICK_REACTIONS};
use super::{MessageList, Picker, RowContext};
use crate::composer::EmojiPicker;
use crate::composer::widgets::icon_button;

/// Fills a menu; the flag adds the reaction submenu, which the toolbar offers as its own button.
type MenuBuilder = Rc<dyn Fn(PopupMenu, bool, &mut Window, &mut Context<PopupMenu>) -> PopupMenu>;

fn label(command: Command) -> SharedString {
    match command {
        Command::Copy => tr(Key::CopyText).into(),
        Command::Reply => tr(Key::Reply).into(),
        Command::Edit => tr(Key::EditMessage).into(),
        Command::Forward => format!("{}…", tr(Key::ForwardMessage)).into(),
        Command::Save => language().pick("Lưu tệp đính kèm…", "Save attachment…").into(),
        Command::Retry => tr(Key::Retry).into(),
        Command::DeleteFailed => tr(Key::Delete).into(),
        Command::Unsend => format!("{}…", tr(Key::Unsend)).into(),
    }
}

impl MessageList {
    pub(super) fn open_overlay(&mut self, overlay: Overlay, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| workspace.open_overlay(overlay, cx));
    }

    pub(super) fn perform(
        &mut self,
        command: Command,
        message: &Message,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let id = message.id.clone();
        match command {
            Command::Copy => cx.write_to_clipboard(ClipboardItem::new_string(message.text.clone())),
            Command::Reply => self.session.update(cx, |session, cx| session.start_reply(id, cx)),
            Command::Edit => self.session.update(cx, |session, cx| session.start_edit(id, cx)),
            Command::Retry => self.session.update(cx, |session, cx| session.retry_failed(id, cx)),
            Command::DeleteFailed => self.session.update(cx, |session, cx| session.delete_failed(id, cx)),
            Command::Forward => self.open_overlay(Overlay::Forward(message.clone()), cx),
            Command::Unsend => self.open_overlay(Overlay::ConfirmUnsend(message.clone()), cx),
            Command::Save => self.save_attachments(message, window, cx),
        }
    }

    fn react(&mut self, message_id: String, emoji: &str, cx: &mut Context<Self>) {
        self.picker = None;
        self.session.update(cx, |session, cx| session.react(message_id, emoji.to_owned(), cx));
        cx.notify();
    }

    pub(super) fn menu_builder(&self, message: &Message, capabilities: Capabilities, cx: &Context<Self>) -> MenuBuilder {
        let view = cx.weak_entity();
        let message = message.clone();
        Rc::new(move |mut menu, with_reactions, window, cx| {
            if with_reactions && policy::can_react(&message, capabilities) {
                let (view, id) = (view.clone(), message.id.clone());
                menu = menu.submenu(tr(Key::React), window, cx, move |menu, _, _| reaction_items(menu, &id, &view));
            }
            for command in policy::commands(&message, capabilities) {
                let destructive = matches!(command, Command::Unsend | Command::DeleteFailed);
                if destructive && !menu.is_empty() {
                    menu = menu.separator();
                }
                let (view, message) = (view.clone(), message.clone());
                let item = PopupMenuItem::new(label(command)).on_click(move |_, window, cx| {
                    view.update(cx, |this, cx| this.perform(command, &message, window, cx)).ok();
                });
                menu = menu.item(if destructive { item.danger() } else { item });
            }
            menu
        })
    }

    /// Hover controls beside the bubble. They take no layout space, so rows never change height.
    pub(super) fn render_toolbar(
        &mut self,
        message: &Message,
        context: &RowContext,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<AnyElement> {
        let is_this = |id: &Option<String>| id.as_deref() == Some(message.id.as_str());
        let picking = self.picker.as_ref().is_some_and(|picker| picker.message_id == message.id);
        let pinned = picking || is_this(&self.open_menu);
        if !(pinned || (is_this(&self.hovered) && !self.moving)) {
            return None;
        }
        let capabilities = context.capabilities;
        let has_menu = policy::commands(message, capabilities).iter().any(|command| *command != Command::Reply);
        let size = context.style.action_size();
        let colors = context.style.colors;
        let button = |part, icon, icon_size, label: &'static str| {
            icon_button(row_id(part, &message.id), icon, icon_size, colors.text, label)
                .size(size)
                .rounded(size / 2.)
                .bg(colors.field)
        };

        let react = if policy::can_react(message, capabilities) {
            Some(self.render_reaction_picker(message, picking, button("react", Glyph::SmileCircle, px(17.), tr(Key::React)), cx).into_any_element())
        } else {
            None
        };
        let reply = if policy::can_reply(message, capabilities) {
            let message = message.clone();
            Some(
                button("reply", Glyph::Reply, px(16.5), tr(Key::Reply))
                    .on_click(cx.listener(move |this, _, window, cx| this.perform(Command::Reply, &message, window, cx))),
            )
        } else {
            None
        };
        let more = if has_menu {
            let menu = self.menu_builder(message, capabilities, cx);
            let anchor = if message.is_outgoing { Anchor::TopRight } else { Anchor::TopLeft };
            let id = message.id.clone();
            Some(
                button("more", Glyph::MenuDots, px(15.), tr(Key::More))
                    .dropdown_menu_with_anchor(anchor, move |popup, window, cx| menu(popup, false, window, cx))
                    .on_open_change(cx.listener(move |this, open: &bool, _, cx| {
                        this.open_menu = open.then(|| id.clone());
                        cx.notify();
                    })),
            )
        } else {
            None
        };
        if react.is_none() && reply.is_none() && more.is_none() {
            return None;
        }

        let bar = h_flex()
            .absolute()
            .top_0()
            .bottom_0()
            .gap(px(5.))
            .px(px(8.))
            .when(message.is_outgoing, |this| this.right(relative(1.)))
            .when(!message.is_outgoing, |this| this.left(relative(1.)))
            .children(react)
            .children(reply)
            .children(more);
        Some(bar.into_any_element())
    }

    fn render_reaction_picker(
        &self,
        message: &Message,
        open: bool,
        trigger: Button,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let view = cx.weak_entity();
        let full = self.picker.as_ref().filter(|_| open).and_then(|picker| picker.full.clone());
        let id = message.id.clone();
        let own_message = message.clone();
        Popover::new(row_id("reaction-picker", &message.id))
            .anchor(if message.is_outgoing { Anchor::BottomRight } else { Anchor::BottomLeft })
            .open(open)
            .on_open_change(cx.listener(move |this, open: &bool, _, cx| {
                this.picker = open.then(|| Picker { message_id: id.clone(), full: None });
                cx.notify();
            }))
            .trigger(trigger)
            .when(full.is_none(), |this| this.rounded_full().px(px(8.)).py(px(5.)))
            .when(full.is_some(), |this| this.p_0())
            .content(move |_, _, cx| match &full {
                Some(picker) => picker.clone().into_any_element(),
                None => reaction_bar(&own_message, &view, cx).into_any_element(),
            })
    }

    fn open_full_picker(&mut self, message_id: String, window: &mut Window, cx: &mut Context<Self>) {
        let view = cx.weak_entity();
        let target = message_id.clone();
        let picker = cx.new(|cx| {
            EmojiPicker::new(
                move |emoji, _, cx| {
                    view.update(cx, |this, cx| this.react(target.clone(), emoji, cx)).ok();
                },
                window,
                cx,
            )
        });
        picker.update(cx, |picker, cx| picker.focus_search(window, cx));
        self.picker = Some(Picker { message_id, full: Some(picker) });
        cx.notify();
    }
}

fn reaction_items(menu: PopupMenu, message_id: &str, view: &WeakEntity<MessageList>) -> PopupMenu {
    QUICK_REACTIONS.into_iter().fold(menu, |menu, emoji| {
        let (view, id) = (view.clone(), message_id.to_owned());
        menu.item(
            PopupMenuItem::element(move |_, _| emoji_image(emoji, px(20.))).accessibility_label(emoji).on_click(
                move |_, _, cx| {
                    view.update(cx, |this, cx| this.react(id.clone(), emoji, cx)).ok();
                },
            ),
        )
    })
}

fn reaction_bar(message: &Message, view: &WeakEntity<MessageList>, cx: &App) -> impl IntoElement {
    let colors = palette(cx);
    let is_used = |emoji: &str| {
        let emoji = normalize_emoji(emoji);
        message.reactions.iter().any(|reaction| normalize_emoji(&reaction.emoji) == emoji)
    };
    h_flex()
        .gap(px(2.))
        .children(QUICK_REACTIONS.map(|emoji| {
            let (view, id) = (view.clone(), message.id.clone());
            Button::new(emoji)
                .ghost()
                .p_0()
                .size(px(38.))
                .rounded(px(10.))
                .selected(is_used(emoji))
                .accessibility_label(emoji)
                .child(emoji_image(emoji, px(28.)))
                .on_click(move |_, _, cx| {
                    view.update(cx, |this, cx| this.react(id.clone(), emoji, cx)).ok();
                })
        }))
        .child({
            let (view, id) = (view.clone(), message.id.clone());
            Button::new("all-emoji")
                .ghost()
                .p_0()
                .ml(px(4.))
                .size(px(34.))
                .rounded(px(17.))
                .bg(colors.field)
                .tooltip(tr(Key::InsertEmoji))
                .accessibility_label(tr(Key::InsertEmoji))
                .child(Icon::new(IconName::Plus).size(px(16.)).text_color(colors.text_muted))
                .on_click(move |_, window, cx| {
                    view.update(cx, |this, cx| this.open_full_picker(id.clone(), window, cx)).ok();
                })
        })
}
