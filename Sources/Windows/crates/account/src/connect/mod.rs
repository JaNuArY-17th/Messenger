//! First-run connect screen and the dialog that adds or re-authenticates one account.
mod form;
mod screens;

use gpui_kit::component::{
    IconName, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex, v_flex,
};
use gpui_kit::*;
use messenger_core::model::ProviderId;
use messenger_store::{Overlay, Workspace};
use messenger_ui::{palette, provider_logo};

use self::form::SignIn;
use crate::widgets::text;

pub struct ConnectView {
    form: Entity<SignIn>,
}

impl ConnectView {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let form = cx.new(|cx| SignIn::new(workspace, ProviderId::Messenger, false, window, cx));
        Self { form }
    }
}

impl Render for ConnectView {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div().size_full().child(self.form.clone())
    }
}

pub struct ConnectDialog {
    workspace: Entity<Workspace>,
    form: Entity<SignIn>,
    _observe: Subscription,
}

impl ConnectDialog {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let provider = match workspace.read(cx).overlay {
            Some(Overlay::Connect(provider)) => provider,
            _ => ProviderId::Messenger,
        };
        let form = cx.new(|cx| SignIn::new(workspace.clone(), provider, true, window, cx));
        let observe = cx.observe(&form, |_, _, cx| cx.notify());
        Self { workspace, form, _observe: observe }
    }
}

impl Render for ConnectDialog {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let viewport = window.viewport_size();
        let provider = self.form.read(cx).provider;
        let workspace = self.workspace.clone();
        v_flex()
            .w((viewport.width - px(40.)).min(px(760.)))
            .h((viewport.height - px(40.)).min(px(720.)))
            .overflow_hidden()
            .rounded(px(20.))
            .border_1()
            .border_color(colors.panel_border)
            .bg(colors.overlay)
            .text_color(colors.text)
            .shadow_lg()
            .child(
                h_flex()
                    .flex_none()
                    .h(px(44.))
                    .px_4()
                    // Balances the close button so the title stays centred.
                    .child(div().w(px(30.)).flex_none())
                    .child(
                        h_flex()
                            .flex_1()
                            .justify_center()
                            .gap(px(6.))
                            .text_size(px(13.5))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(provider_logo(provider, px(18.)))
                            .child(provider.title()),
                    )
                    .child(
                        Button::new("connect-close")
                            .ghost()
                            .small()
                            .icon(IconName::Close)
                            .tooltip(text("Đóng", "Close"))
                            .accessibility_label(text("Đóng", "Close"))
                            .on_click(move |_, _, cx| {
                                workspace.update(cx, |workspace, cx| workspace.close_overlay(cx))
                            }),
                    ),
            )
            .child(div().flex_1().min_h_0().child(self.form.clone()))
    }
}
