//! Everything in this crate on one page: `cargo run -p messenger-ui --example gallery [light|dark|solid-dark|…]`.
//!
//! Opens without taking the foreground. The settings it changes stay in memory.
use gpui_kit::base::TextSelectionLayer;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::switch::Switch;
use gpui_kit::component::{Disableable as _, TitleBar};
use gpui_kit::*;
use messenger_core::model::{ConversationAvatarMember, ProviderId};
use messenger_store::{Appearance, Settings};
use messenger_ui::*;

const LONG: &str = "Chúc mừng sinh nhật 🎂🎉 bạn yêu! Tối nay 7 giờ mình qua đón nhé 🥰, nhớ mặc áo ấm vì trời \
    trở lạnh ❄️🧣. Gia đình 👨‍👩‍👧‍👦 gửi lời chúc, cờ 🇻🇳🏳️‍🌈, tông da 👍🏽👩🏿‍💻 và @Phương Anh xem https://example.com nha";

struct Gallery {
    clicked: Option<usize>,
}

fn main() {
    let mode = std::env::args().nth(1).unwrap_or_default();
    gpui_kit::application().with_assets(Assets).run(move |cx| {
        gpui_kit::init(cx);
        cx.set_global(Settings {
            appearance: match () {
                _ if mode.contains("dark") => Appearance::Dark,
                _ if mode.contains("light") => Appearance::Light,
                _ => Appearance::System,
            },
            translucent: !mode.contains("solid"),
            ..Settings::default()
        });
        messenger_ui::init(cx);
        cx.on_window_closed(|cx, _| cx.quit()).detach();
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::centered(None, size(px(980.), px(800.)), cx)),
            focus: false,
            ..TitleBar::window_options()
        };
        gpui_kit::open_window(options, cx, |window, cx| {
            window.set_window_title("messenger-ui gallery");
            cx.new(|_| Gallery { clicked: None })
        })
        .detach();
    });
}

impl Render for Gallery {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let left = panel(cx)
            .w(px(400.))
            .child(self.settings(cx))
            .child(swatches(cx))
            .child(section("Biểu tượng · Glyphs", cx).child(glyphs(cx)))
            .child(section("Nút · Buttons", cx).child(buttons()));
        let right = panel(cx)
            .flex_1()
            .min_w_0()
            .child(section("Ảnh đại diện · Avatars", cx).child(avatars(cx)))
            .child(section("Chữ và emoji · Text and emoji", cx).child(self.bubbles(cx)))
            .child(section("Emoji", cx).child(emoji_grid()));
        div()
            .size_full()
            .bg(colors.window)
            .text_color(colors.text)
            .font(ui_font(cx))
            .flex()
            .flex_col()
            .child(TitleBar::new().child("messenger-ui"))
            .child(div().flex_1().min_h_0().flex().gap_3().p_3().child(left).child(right))
            .child(TextSelectionLayer)
    }
}

fn panel(cx: &App) -> Div {
    glass(px(14.), cx).p_4().flex().flex_col().gap_4().overflow_hidden()
}

fn section(title: &'static str, cx: &App) -> Div {
    let title = div().text_sm().text_color(palette(cx).text_muted).child(title);
    div().flex().flex_col().gap_2().child(title)
}

fn swatches(cx: &App) -> Div {
    let p = palette(cx);
    let colors = [
        ("accent", p.accent, p.on_accent),
        ("window", p.window, p.text),
        ("overlay", p.overlay, p.text),
        ("field", p.field, p.text_muted),
        ("hover", p.hover, p.text),
        ("selected", p.selected, p.text),
        ("bubble in", p.bubble_in, p.bubble_in_text),
        ("bubble out", p.bubble_out, p.bubble_out_text),
    ];
    let swatch = |(name, fill, text): (&'static str, Hsla, Hsla)| {
        div().px_2().py_1().rounded_md().bg(fill).text_color(text).text_sm().child(name)
    };
    let words = [
        ("accent", p.accent_text),
        ("muted", p.text_muted),
        ("danger", p.danger),
        ("success", p.success),
        ("warning", p.warning),
    ];
    section("Màu · Palette", cx)
        .child(div().flex().flex_wrap().gap_1p5().children(colors.map(swatch)))
        .child(div().flex().gap_3().children(words.map(|(name, color)| div().text_color(color).child(name))))
}

fn glyphs(cx: &App) -> Div {
    let accent = palette(cx).accent_text;
    let icons = Glyph::ALL.iter().enumerate().map(|(ix, name)| {
        let icon = glyph(*name, px(18.));
        if ix % 7 == 0 { icon.text_color(accent) } else { icon }
    });
    let logos = ProviderId::ALL.map(|provider| provider_logo(provider, px(28.)));
    div().flex().flex_wrap().gap_2p5().children(icons).children(logos)
}

fn buttons() -> Div {
    let row = || div().flex().items_center().gap_2();
    div()
        .flex()
        .flex_col()
        .gap_2()
        .child(
            row()
                .child(Button::new("primary").primary().label("Gửi"))
                .child(Button::new("default").label("Thêm người"))
                .child(Button::new("ghost").ghost().label("Hủy"))
                .child(Button::new("danger").danger().label("Xóa"))
                .child(Button::new("disabled").primary().disabled(true).label("Gửi")),
        )
        .child(
            row()
                .child(Button::new("phone").ghost().icon(Glyph::Phone).tooltip("Gọi"))
                .child(Button::new("video").ghost().icon(Glyph::Videocamera).tooltip("Gọi video"))
                .child(Switch::new("on").checked(true))
                .child(Switch::new("off")),
        )
}

fn avatars(cx: &App) -> Div {
    let member = |name: &str| ConversationAvatarMember {
        id: name.to_owned().into(),
        name: name.into(),
        avatar_url: String::new(),
    };
    let group = |names: &[&str]| Some(names.iter().map(|name| member(name)).collect());
    let people = ["Nguyễn Văn An", "Phương Anh", "Đức", "Emma Watson", "❤️ Mẹ"];
    let row = || div().flex().items_center().gap_3();
    let marked = ProviderId::ALL.into_iter().zip(["Minh Châu", "Tuấn", "Hà Giang"]).map(|(provider, name)| {
        let avatar = Avatar::new(name, px(44.)).provider_mark(provider);
        div().p_2().rounded_lg().bg(palette(cx).selected).child(avatar)
    });
    div()
        .flex()
        .flex_col()
        .gap_2()
        .child(row().children(people.map(|name| Avatar::new(name, px(44.)))))
        .child(
            row()
                .children(marked)
                .child(Avatar::new("Nhóm", px(56.)).members(group(&["An", "Bình"])))
                .child(
                    Avatar::new("Nhóm", px(56.)).members(group(&["Chi", "Dũng", "Giang"])).provider_mark(ProviderId::Zalo),
                ),
        )
}

fn emoji_grid() -> Div {
    let shown = emoji_catalog().iter().flat_map(|group| group.items.iter().take(7));
    div().flex().flex_wrap().gap_1p5().children(shown.map(|(emoji, _)| emoji_image(emoji, px(26.))))
}

impl Gallery {
    fn settings(&self, cx: &Context<Self>) -> Div {
        let settings = Settings::get(cx);
        let appearances = [("Hệ thống", Appearance::System), ("Sáng", Appearance::Light), ("Tối", Appearance::Dark)];
        let row = || div().flex().items_center().gap_1p5();
        section("Giao diện · Appearance", cx)
            .child(row().children(appearances.map(|(label, appearance)| {
                let button = Button::new(label).label(label);
                let button = if settings.appearance == appearance { button.primary() } else { button.ghost() };
                button.on_click(move |_, _, cx| Settings::update(cx, |settings| settings.appearance = appearance))
            })))
            .child(row().children(AccentTheme::ALL.map(|theme| {
                let ring = if settings.accent == theme.id() { palette(cx).text } else { transparent_black() };
                let swatch = div().id(theme.id()).size_6().rounded_full().bg(theme.color()).border_2().border_color(ring);
                swatch.on_click(move |_, _, cx| Settings::update(cx, |settings| settings.accent = theme.id().into()))
            })))
    }

    fn bubbles(&self, cx: &Context<Self>) -> Div {
        let p = palette(cx);
        let range = |part: &str| LONG.find(part).map(|start| start..start + part.len()).unwrap();
        let (mention, link) = (range("@Phương Anh"), range("https://example.com"));
        let bold = HighlightStyle { font_weight: Some(FontWeight::MEDIUM), ..Default::default() };
        let underlined = HighlightStyle {
            underline: Some(UnderlineStyle { thickness: px(1.), ..Default::default() }),
            ..Default::default()
        };
        let view = cx.entity();
        let long = EmojiText::new(LONG)
            .highlights(vec![(mention.clone(), bold), (link.clone(), underlined)])
            .selectable("long")
            .on_click(vec![mention, link], move |ix, _, cx| {
                view.update(cx, |this, cx| {
                    this.clicked = Some(ix);
                    cx.notify();
                })
            });
        let bubble = |fill: Hsla, text: Hsla| div().px_3().py_2().rounded_2xl().bg(fill).text_color(text);
        let clicked = self.clicked.map_or("—".into(), |ix| format!("#{ix}"));
        div()
            .flex()
            .flex_col()
            .gap_2()
            .child(div().flex().child(bubble(p.bubble_in, p.bubble_in_text).max_w(px(330.)).child(long)))
            .child(
                div().flex().justify_end().child(
                    bubble(p.bubble_out, p.bubble_out_text).max_w(px(260.)).child(EmojiText::new("Dạ vâng ạ 😂😂😂 cảm ơn nhiều 💙")),
                ),
            )
            .child(div().w(px(230.)).truncate().child(EmojiText::new(LONG)))
            .child(div().w(px(230.)).line_clamp(2).text_ellipsis().child(EmojiText::new(LONG)))
            .child(div().w(px(230.)).child(EmojiText::new("😀".repeat(24))))
            .child(div().text_sm().text_color(p.text_muted).child(format!("Clicked range: {clicked}")))
    }
}
