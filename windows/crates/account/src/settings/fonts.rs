//! The font card: choose, import and remove interface fonts.
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::tag::Tag;
use gpui_kit::component::{Selectable as _, Sizable as _, h_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_store::Settings;
use messenger_ui::{FontChoice, Glyph, font_choices, import_fonts, palette, remove_font};

use super::SettingsView;
use super::widgets::{card, error_row, row};
use crate::widgets::text;

impl SettingsView {
    pub(super) fn font_card(&self, cx: &mut Context<Self>) -> AnyElement {
        let import = Button::new("font-import")
            .small()
            .primary()
            .label(tr(Key::ImportFontButton))
            .on_click(cx.listener(|this, _, window, cx| this.pick_fonts(window, cx)));
        let hint = text(
            "Hỗ trợ .ttf và .otf. Ký tự tiếng Việt bị thiếu sẽ dùng Google Sans.",
            "Supports .ttf and .otf. Missing Vietnamese letters are drawn with Google Sans.",
        );
        let mut rows = vec![row(text("Thêm font", "Add fonts"), Some(hint.into()), import, cx)];
        rows.extend(self.font_error.clone().map(|error| error_row(error, cx)));
        let choices = font_choices(cx);
        // A saved font that no longer exists is drawn with the default, so mark the default.
        let saved = &Settings::get(cx).font_id;
        let selected =
            choices.iter().find(|choice| choice.id == *saved).map(|choice| choice.id.clone()).unwrap_or_default();
        rows.extend(choices.into_iter().enumerate().map(|(index, choice)| font_row(index, choice, &selected, cx)));
        card(tr(Key::FontSectionTitle), rows, cx)
    }

    fn pick_fonts(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let options = PathPromptOptions { files: true, directories: false, multiple: true, prompt: None };
        let paths = cx.prompt_for_paths(options);
        cx.spawn_in(window, async move |this, cx| {
            let picked = paths.await;
            this.update(cx, |this, cx| {
                let result = match picked {
                    Ok(Ok(Some(paths))) => import_fonts(&paths, cx),
                    Ok(Ok(None)) | Err(_) => return,
                    Ok(Err(error)) => Err(error),
                };
                this.font_error = result.err().map(|error| {
                    let title = text("Không tải được font", "Could not import the font");
                    format!("{title}: {error:#}")
                });
                cx.notify();
            })
        })
        .detach();
    }
}

fn font_row(index: usize, choice: FontChoice, selected: &str, cx: &mut Context<SettingsView>) -> AnyElement {
    let colors = palette(cx);
    let is_selected = choice.id == selected;
    let name: SharedString =
        if choice.id.is_empty() { tr(Key::DefaultFontName).into() } else { choice.family.clone() };
    let badge = if choice.supports_vietnamese {
        Tag::success().child(tr(Key::VietnameseSupportedBadge))
    } else {
        Tag::warning().child(tr(Key::VietnameseFallbackBadge))
    };
    let id = choice.id.clone();
    let select = Button::new(("font", index))
        .ghost()
        .flex_1()
        .min_w_0()
        .h(px(32.))
        .selected(is_selected)
        .accessibility_label(name.clone())
        .child(
            h_flex()
                .w_full()
                .gap(px(10.))
                .child(
                    div()
                        .size(px(14.))
                        .flex_none()
                        .rounded_full()
                        .border_color(if is_selected { colors.accent } else { colors.text_muted })
                        .map(|dot| if is_selected { dot.border(px(4.5)) } else { dot.border_1() }),
                )
                .child(div().min_w_0().truncate().font_family(choice.family).child(name))
                .child(badge.small()),
        )
        .on_click(move |_, _, cx| {
            let id = id.clone();
            Settings::update(cx, |settings| settings.font_id = id);
        });
    let remove = choice.imported.then(|| {
        Button::new(("font-remove", index))
            .ghost()
            .small()
            .icon(Glyph::Close)
            .tooltip(tr(Key::RemoveFontHelp))
            .accessibility_label(tr(Key::RemoveFontHelp))
            .on_click(cx.listener(move |this, _, _, cx| {
                remove_font(&choice.id, cx);
                this.font_error = None;
                cx.notify();
            }))
    });
    h_flex().gap(px(8.)).px(px(8.)).py(px(6.)).child(select).children(remove).into_any_element()
}
