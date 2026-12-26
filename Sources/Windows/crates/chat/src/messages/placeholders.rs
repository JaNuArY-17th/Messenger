//! Rows and screens without messages: history header, typing footer, skeletons and empty states.
use std::time::Duration;

use gpui_kit::component::{
    Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    skeleton::Skeleton,
    spinner::Spinner,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, Language, tr};
use messenger_core::model::{resolve_typing_senders, typing_subtitle};
use messenger_store::{ConnectionState, Overlay, ThreadLoadState};
use messenger_ui::{Avatar, Glyph, glyph, palette};

use super::bubble::small_text;
use super::{MessageList, RowContext};
use crate::composer::widgets::chat_accent;

impl MessageList {
    pub(super) fn render_history_header(&self, context: &RowContext, cx: &mut Context<Self>) -> AnyElement {
        let session = self.session.read(cx);
        let colors = context.style.colors;
        let faint = |text: &'static str| small_text(text, 11., colors.text_muted.opacity(0.8)).into_any_element();
        if session.is_loading_older {
            return older_skeleton(context.style.accent);
        }
        let content = if session.history_needs_retry {
            Button::new("retry-older")
                .ghost()
                .small()
                .label(tr(Key::RetryLoadOlder))
                .on_click(cx.listener(|this, _, _, cx| this.session.update(cx, |session, cx| session.load_older(cx))))
                .into_any_element()
        } else if session.has_more_before {
            div().into_any_element()
        } else if matches!(session.connection, ConnectionState::Online | ConnectionState::Syncing) {
            faint(tr(Key::BeginningOfHistory))
        } else {
            faint(tr(Key::CachedHistoryOffline))
        };
        h_flex().w_full().h(px(36.)).justify_center().child(content).into_any_element()
    }

    pub(super) fn render_footer(&self, context: &RowContext, cx: &mut Context<Self>) -> AnyElement {
        let colors = context.style.colors;
        let typing = self.typing.then(|| {
            let messages = self.session.read(cx).active_messages();
            let senders = resolve_typing_senders(
                &self.typing_senders,
                messages,
                context.is_group,
                context.avatar_url.as_deref(),
                context.title.as_ref(),
            );
            let label = typing_subtitle(
                &senders,
                context.is_group,
                context.language == Language::Vi,
                tr(Key::TypingIndicator),
            );
            let avatars = if senders.is_empty() {
                div()
                    .size(px(26.))
                    .rounded_full()
                    .bg(colors.text_muted.opacity(0.24))
                    .flex()
                    .items_center()
                    .justify_center()
                    .child(glyph(Glyph::UserCircle, px(16.)).text_color(colors.text_muted))
                    .into_any_element()
            } else {
                h_flex()
                    .items_center()
                    .children(senders.iter().take(3).enumerate().map(|(index, sender)| {
                        let avatar = Avatar::new(sender.name.clone(), px(26.))
                            .url(sender.avatar_url.clone())
                            .fetcher(context.fetcher.clone());
                        div()
                            .rounded_full()
                            .when(index > 0, |this| this.ml(px(-8.)).border_1().border_color(colors.panel))
                            .child(avatar)
                    }))
                    .into_any_element()
            };
            h_flex()
                .id("typing")
                .role(Role::Status)
                .aria_label(label)
                .items_end()
                .gap(px(8.))
                .px(px(16.))
                .pt(px(6.))
                .child(avatars)
                .child(
                    h_flex()
                        .gap(px(5.))
                        .px(px(13.))
                        .py(px(10.))
                        .rounded_full()
                        .bg(context.style.incoming)
                        .children((0..3).map(|dot| typing_dot(dot, context.style.accent, colors.text_muted))),
                )
        });
        div().w_full().pb(px(14.)).children(typing).into_any_element()
    }

    pub(super) fn render_empty(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let session = self.session.read(cx);
        let accent = chat_accent(session, cx);
        let is_e2ee = session
            .active_thread()
            .map(|thread| thread.is_e2ee)
            .or(session.header.as_ref().map(|header| header.is_e2ee))
            .unwrap_or_default();
        let restore_needed = session.restore.needed;
        match session.load_state {
            ThreadLoadState::Loading => {
                let icon = if is_e2ee { Glyph::Lock } else { Glyph::ChatRoundDots };
                loading_screen(icon, tr(Key::LoadingMessages), accent, cx)
            }
            ThreadLoadState::Recovering if is_e2ee => {
                loading_screen(Glyph::ShieldLock, tr(Key::SyncingEncryptedMessages), accent, cx)
            }
            ThreadLoadState::Recovering => {
                loading_screen(Glyph::Refresh, tr(Key::ReloadingConversation), accent, cx)
            }
            ThreadLoadState::EmptyTimeout => {
                let icon = if is_e2ee { Glyph::ShieldLock } else { Glyph::ChatRoundDots };
                message_screen(icon, tr(Key::MessagesNotLoadedYet), accent, cx)
                    .child(
                        h_flex()
                            .gap(px(10.))
                            .child(
                                Button::new("reload-chat").primary().small().label(tr(Key::ReloadChat)).on_click(
                                    cx.listener(|this, _, _, cx| {
                                        this.session.update(cx, |session, cx| session.retry_load(cx));
                                    }),
                                ),
                            )
                            .children(is_e2ee.then(|| self.restore_button(false, cx))),
                    )
                    .into_any_element()
            }
            ThreadLoadState::Idle if restore_needed => {
                message_screen(Glyph::ShieldLock, tr(Key::EncryptedRestorePromptTitle), accent, cx)
                    .child(
                        div()
                            .max_w(px(320.))
                            .text_center()
                            .text_size(px(12.5))
                            .text_color(palette(cx).text_muted)
                            .child(tr(Key::EncryptedRestorePromptBody)),
                    )
                    .child(self.restore_button(true, cx))
                    .into_any_element()
            }
            ThreadLoadState::Idle => div().into_any_element(),
        }
    }

    fn restore_button(&self, primary: bool, cx: &mut Context<Self>) -> Button {
        let button = Button::new("restore-messages").small().label(tr(Key::RestoreEncryptedMessages));
        if primary { button.primary() } else { button }
            .on_click(cx.listener(|this, _, _, cx| this.open_overlay(Overlay::Restore, cx)))
    }
}

fn typing_dot(index: usize, active: Hsla, idle: Hsla) -> impl IntoElement {
    div().size(px(6.5)).rounded_full().bg(idle.opacity(0.38)).with_animation(
        ("typing-dot", index),
        Animation::new(Duration::from_millis(900)).repeat_synced().with_max_fps(20.),
        move |dot, t| {
            if (t * 3.) as usize == index { dot.bg(active.opacity(0.95)) } else { dot }
        },
    )
}

fn message_screen(icon: Glyph, title: &'static str, accent: Hsla, cx: &App) -> Div {
    v_flex()
        .size_full()
        .p(px(24.))
        .gap(px(14.))
        .items_center()
        .justify_center()
        .child(glyph(icon, px(32.)).text_color(accent.opacity(0.85)))
        .child(
            div()
                .text_size(px(14.))
                .font_weight(FontWeight::SEMIBOLD)
                .text_center()
                .text_color(palette(cx).text)
                .child(title),
        )
}

fn bone(width: f32, height: f32) -> Skeleton {
    Skeleton::new().w(px(width)).h(px(height)).rounded(px(height / 2.))
}

fn incoming_bones(avatar: f32, height: f32, widths: &[f32]) -> Div {
    h_flex()
        .items_end()
        .gap(px(8.))
        .child(bone(avatar, avatar))
        .child(v_flex().gap(px(4.)).children(widths.iter().map(|width| bone(*width, height))))
}

fn outgoing_bones(height: f32, widths: &[f32], accent: Hsla) -> Div {
    v_flex()
        .w_full()
        .items_end()
        .gap(px(4.))
        .children(widths.iter().map(|width| bone(*width, height).bg(accent.opacity(0.18))))
}

fn loading_screen(icon: Glyph, text: &'static str, accent: Hsla, cx: &App) -> AnyElement {
    let colors = palette(cx);
    div()
        .relative()
        .size_full()
        .overflow_hidden()
        .child(
            v_flex()
                .absolute()
                .inset_0()
                .justify_end()
                .gap(px(14.))
                .px(px(16.))
                .pb(px(16.))
                .child(incoming_bones(28., 34., &[180., 240.]))
                .child(outgoing_bones(34., &[150.], accent))
                .child(incoming_bones(28., 34., &[210.]))
                .child(outgoing_bones(34., &[195., 128.], accent))
                .child(incoming_bones(28., 34., &[148., 220.]))
                .child(outgoing_bones(34., &[172.], accent))
                .child(incoming_bones(28., 34., &[164.])),
        )
        .child(
            h_flex().absolute().top(px(18.)).left_0().right_0().justify_center().child(
                h_flex()
                    .id("loading-status")
                    .role(Role::Status)
                    .aria_label(text)
                    .gap(px(8.))
                    .px(px(14.))
                    .py(px(7.))
                    .rounded_full()
                    .bg(colors.overlay)
                    .border_1()
                    .border_color(colors.panel_border)
                    .shadow_sm()
                    .child(glyph(icon, px(12.5)).text_color(accent))
                    .child(small_text(text, 12., colors.text_muted)),
            ),
        )
        .into_any_element()
}

fn older_skeleton(accent: Hsla) -> AnyElement {
    v_flex()
        .w_full()
        .h(px(148.))
        .px(px(16.))
        .py(px(8.))
        .gap(px(10.))
        .child(h_flex().w_full().justify_center().child(Spinner::new().xsmall()))
        .child(incoming_bones(24., 28., &[168.]))
        .child(outgoing_bones(28., &[136.], accent))
        .child(incoming_bones(24., 26., &[122.]))
        .into_any_element()
}
