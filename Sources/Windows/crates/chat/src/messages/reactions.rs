//! Who reacted to a message. The shell draws the scrim and closes it with Escape.
use gpui_kit::component::{
    Selectable as _, Sizable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    scroll::ScrollableElement as _,
    skeleton::Skeleton,
    v_flex,
};
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::{Message, MessageReaction, MessageReactionDetail, ProviderId};
use messenger_core::usecase::reactions::normalize_emoji;
use messenger_store::media::MediaFetcher;
use messenger_store::{Overlay, Session, Workspace};
use messenger_ui::{Avatar, emoji_image, palette};

use super::bubble::small_text;
use crate::composer::widgets::close_button;
use crate::details::url_host;

pub struct ReactionDetails {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    message: Option<Message>,
    /// Emoji tab, or `None` for all.
    filter: Option<String>,
    _subscriptions: [Subscription; 1],
}

impl ReactionDetails {
    pub fn new(workspace: Entity<Workspace>, _window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let message = match &workspace.read(cx).overlay {
            Some(Overlay::Reactions(message)) => Some(message.clone()),
            _ => None,
        };
        if let Some(message) = &message {
            let id = message.id.clone();
            session.update(cx, |session, cx| session.load_reaction_details(id, cx));
        }
        let observer = cx.observe(&workspace, |_, _, cx| cx.notify());
        Self { workspace, session, message, filter: None, _subscriptions: [observer] }
    }

    fn close(&mut self, cx: &mut Context<Self>) {
        self.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
    }

    fn remove(&mut self, emoji: &str, cx: &mut Context<Self>) {
        if let Some(message) = &self.message {
            let id = message.id.clone();
            self.session.update(cx, |session, cx| session.react(id, emoji.to_owned(), cx));
        }
        self.close(cx);
    }

    fn matches(&self, emoji: &str) -> bool {
        self.filter.as_ref().is_none_or(|filter| normalize_emoji(filter) == normalize_emoji(emoji))
    }

    fn render_tab(&self, emoji: Option<&str>, count: i64, cx: &mut Context<Self>) -> Button {
        let colors = palette(cx);
        let selected = match (&self.filter, emoji) {
            (Some(_), Some(emoji)) => self.matches(emoji),
            (None, None) => true,
            _ => false,
        };
        let label = match emoji {
            Some(_) => count.to_string(),
            None => format!("{} {count}", tr(Key::AllReactionsTab)),
        };
        let filter = emoji.map(str::to_owned);
        Button::new(SharedString::from(format!("reaction-tab-{}", emoji.unwrap_or("all"))))
            .ghost()
            .small()
            .selected(selected)
            .accessibility_label(emoji.map_or_else(|| label.clone(), |emoji| format!("{emoji} {label}")))
            .child(
                h_flex()
                    .gap(px(5.))
                    .children(emoji.map(|emoji| emoji_image(emoji, px(16.))))
                    .child(small_text(label, 13., if selected { colors.accent } else { colors.text_muted })),
            )
            .on_click(cx.listener(move |this, _, _, cx| {
                this.filter = filter.clone();
                cx.notify();
            }))
    }

    fn render_person(
        &self,
        detail: &MessageReactionDetail,
        fetcher: &MediaFetcher,
        provider: ProviderId,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let colors = palette(cx);
        let subtitle = detail.subtitle.clone().filter(|text| !text.is_empty());
        let row = h_flex()
            .id(SharedString::from(format!("reactor-{}", detail.id)))
            .w_full()
            .gap(px(12.))
            .px(px(16.))
            .py(px(7.))
            .child(
                Avatar::new(detail.reactor_name.clone(), px(38.)).url(detail.avatar_url.clone()).fetcher(fetcher.clone()),
            )
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .gap(px(2.))
                    .child(
                        small_text(detail.reactor_name.clone(), 13.5, colors.text)
                            .font_weight(FontWeight::SEMIBOLD)
                            .truncate(),
                    )
                    .children(subtitle.map(|text| small_text(text, 11.5, colors.text_muted).truncate())),
            )
            .child(emoji_image(&detail.emoji, px(22.)));
        let profile = detail.profile_href.as_deref().and_then(|href| profile_url(provider, href));
        let emoji = detail.emoji.clone();
        if !detail.can_remove && profile.is_none() {
            return row.into_any_element();
        }
        row.role(Role::Button)
            .aria_label(detail.reactor_name.clone())
            .hover(|this| this.bg(colors.hover))
            .on_click(cx.listener(move |this, _, _, cx| match &profile {
                Some(url) => cx.open_url(url),
                None => this.remove(&emoji, cx),
            }))
            .into_any_element()
    }

    /// Shown while nobody is known by name: one row per emoji.
    fn render_total(&self, reaction: &MessageReaction, cx: &mut Context<Self>) -> AnyElement {
        let colors = palette(cx);
        let emoji = reaction.emoji.clone();
        h_flex()
            .w_full()
            .gap(px(12.))
            .px(px(14.))
            .py(px(10.))
            .child(emoji_image(&reaction.emoji, px(22.)))
            .child(small_text(reaction.count.max(1).to_string(), 14., colors.text))
            .child(div().flex_1())
            .child(
                Button::new(SharedString::from(format!("remove-reaction-{emoji}")))
                    .ghost()
                    .small()
                    .label(tr(Key::ClickToRemoveReaction))
                    .on_click(cx.listener(move |this, _, _, cx| this.remove(&emoji, cx))),
            )
        .into_any_element()
    }
}

/// One tab per emoji, in order of appearance, counted from the people when they are known.
fn tabs(details: &[MessageReactionDetail], reactions: &[MessageReaction]) -> Vec<MessageReaction> {
    if details.is_empty() {
        return reactions.to_vec();
    }
    let mut tabs: Vec<MessageReaction> = Vec::new();
    for detail in details {
        let emoji = normalize_emoji(&detail.emoji);
        match tabs.iter_mut().find(|tab| normalize_emoji(&tab.emoji) == emoji) {
            Some(tab) => tab.count += 1,
            None => tabs.push(MessageReaction { emoji: detail.emoji.clone(), count: 1, ..Default::default() }),
        }
    }
    tabs
}

/// Web profile of a person, only on the provider's own site.
fn profile_url(provider: ProviderId, href: &str) -> Option<String> {
    match provider {
        ProviderId::Messenger if href.starts_with('/') && !href.starts_with("//") => {
            Some(format!("https://www.messenger.com{href}"))
        }
        ProviderId::Messenger => href.starts_with("https://").then(|| href.to_owned()),
        ProviderId::Instagram => (href.starts_with("https://") && url_host(href) == Some("www.instagram.com"))
            .then(|| href.to_owned()),
        ProviderId::Zalo | ProviderId::Telegram | ProviderId::WhatsApp => None,
    }
}

impl Render for ReactionDetails {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let (provider, fetcher, loading) = (session.provider, session.media_fetcher(), session.is_loading_reactions);
        let details = if loading { Vec::new() } else { session.reaction_details.clone() };
        let reactions = self.message.as_ref().map_or(&[][..], |message| &message.reactions);
        let tabs = tabs(&details, reactions);
        let total = tabs.iter().map(|tab| tab.count.max(1)).sum();

        let mut bar = vec![self.render_tab(None, total, cx)];
        bar.extend(tabs.iter().map(|tab| self.render_tab(Some(&tab.emoji), tab.count, cx)));

        let list = v_flex().py(px(8.)).gap(px(4.));
        let list = if loading {
            list.children((0..3).map(|_| reactor_skeleton()))
        } else if details.is_empty() {
            list.children(tabs.iter().filter(|tab| self.matches(&tab.emoji)).map(|tab| self.render_total(tab, cx)))
        } else {
            let people = details.iter().filter(|detail| self.matches(&detail.emoji));
            list.children(people.map(|detail| self.render_person(detail, &fetcher, provider, cx)))
        };

        v_flex()
            .id("reaction-details")
            .role(Role::Dialog)
            .aria_label(tr(Key::MessageReactionsTitle))
            .occlude()
            .w(px(440.))
            .max_h(px(380.))
            .rounded(px(14.))
            .bg(colors.overlay)
            .border_1()
            .border_color(colors.panel_border)
            .shadow_lg()
            .text_color(colors.text)
            .child(
                h_flex()
                    .relative()
                    .flex_none()
                    .h(px(54.))
                    .justify_center()
                    .child(
                        div().text_size(px(16.)).font_weight(FontWeight::BOLD).child(tr(Key::MessageReactionsTitle)),
                    )
                    .child(div().absolute().right(px(14.)).child(
                        close_button("close-reactions", cx).on_click(cx.listener(|this, _, _, cx| this.close(cx))),
                    )),
            )
            .child(
                h_flex()
                    .id("reaction-tabs")
                    .flex_none()
                    .gap(px(4.))
                    .px(px(14.))
                    .pb(px(8.))
                    .overflow_x_scroll()
                    .border_b_1()
                    .border_color(colors.panel_border)
                    .children(bar),
            )
            .child(div().flex_1().min_h(px(140.)).overflow_y_scrollbar().child(list))
    }
}

fn reactor_skeleton() -> impl IntoElement {
    let bone = |width: f32, height: f32| Skeleton::new().w(px(width)).h(px(height)).rounded(px(height / 2.));
    h_flex()
        .w_full()
        .gap(px(12.))
        .px(px(16.))
        .py(px(7.))
        .child(bone(38., 38.))
        .child(v_flex().flex_1().gap(px(5.)).child(bone(128., 12.)).child(bone(96., 10.)))
        .child(bone(20., 20.))
}

#[cfg(test)]
mod tests {
    use messenger_core::model::{MessageReaction, MessageReactionDetail, ProviderId};

    use super::{profile_url, tabs};

    #[test]
    fn tabs_count_people_and_ignore_variation_selectors() {
        let person = |emoji: &str| MessageReactionDetail { emoji: emoji.into(), ..Default::default() };
        let known = tabs(&[person("❤"), person("👍"), person("❤\u{fe0f}")], &[]);
        assert_eq!(known.iter().map(|tab| tab.count).collect::<Vec<_>>(), [2, 1]);
        let fallback = [MessageReaction { emoji: "😆".into(), count: 4, ..Default::default() }];
        assert_eq!(tabs(&[], &fallback), fallback);
    }

    #[test]
    fn profiles_open_on_the_providers_site_only() {
        use ProviderId::*;
        assert_eq!(profile_url(Messenger, "/t/7").as_deref(), Some("https://www.messenger.com/t/7"));
        assert_eq!(profile_url(Messenger, "//evil.example"), None);
        assert_eq!(profile_url(Messenger, "file:///c:/x"), None);
        assert_eq!(profile_url(Instagram, "https://evil.example/www.instagram.com"), None);
        assert!(profile_url(Instagram, "https://www.instagram.com/ada/").is_some());
    }
}
