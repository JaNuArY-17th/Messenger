//! GPUI Custom Sticker Studio dialog styled with the app's `glass` / `palette` tokens
//! (supports Solid Light, Solid Dark, Mica, and Acrylic backdrops).
use std::path::PathBuf;

use gpui_kit::component::{
    button::{Button, ButtonVariants as _},
    input::{Input, InputState},
    spinner::Spinner,
};
use gpui_kit::*;
use gpui_kit::gpui_base::Disableable as _;
use gpui_kit::gpui_component::Sizable as _;
use gpui_kit::prelude::FluentBuilder as _;
use messenger_core::custom_stickers::{
    CutoutModelStatus, CustomSticker, CustomStickerStore, CustomStickerStyle,
    DEFAULT_ONNX_MODEL_APPROX_BYTES, default_onnx_model_path, download_default_onnx_model,
    onnx_model_status,
};
use messenger_store::{MediaPick, Session};
use messenger_ui::{glass, palette};

use super::custom_render::{OnDemandOnnxCutout, render_sticker};
use super::super::widgets::close_button;

pub(crate) struct CustomStickerStudio {
    session: Entity<Session>,
    on_close: Box<dyn Fn(&mut Window, &mut App)>,
    name_input: Entity<InputState>,
    source_path: Option<PathBuf>,
    cutout: bool,
    shadow: bool,
    outline_width: i32,
    model_status: CutoutModelStatus,
    downloading_model: bool,
    saving: bool,
    error: Option<SharedString>,
}

impl CustomStickerStudio {
    pub(crate) fn new(
        session: Entity<Session>,
        initial_path: Option<PathBuf>,
        on_close: impl Fn(&mut Window, &mut App) + 'static,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let name_input = cx.new(|cx| InputState::new(window, cx).placeholder("Tên sticker (vd: Mèo ngủ)"));
        let model_status = onnx_model_status(&default_onnx_model_path());
        Self {
            session,
            on_close: Box::new(on_close),
            name_input,
            source_path: initial_path,
            cutout: true,
            shadow: true,
            outline_width: 10,
            model_status,
            downloading_model: false,
            saving: false,
            error: None,
        }
    }

    fn style(&self) -> CustomStickerStyle {
        CustomStickerStyle {
            cutout: self.cutout,
            outline_width: self.outline_width,
            outline_color: "#FFFFFF".to_string(),
            shadow: self.shadow,
        }
    }

    fn pick_image(&mut self, cx: &mut Context<Self>) {
        let rx = cx.prompt_for_paths(PathPromptOptions {
            files: true,
            directories: false,
            multiple: false,
            prompt: Some("Chọn ảnh để tạo sticker".into()),
        });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(paths))) = rx.await else { return };
            let Some(first) = paths.into_iter().next() else { return };
            this.update(cx, |this, cx| {
                this.source_path = Some(first);
                this.error = None;
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn download_model(&mut self, cx: &mut Context<Self>) {
        if self.downloading_model {
            return;
        }
        self.downloading_model = true;
        self.error = None;
        cx.notify();
        let task = cx.background_executor().spawn(async move { download_default_onnx_model() });
        cx.spawn(async move |this, cx| {
            let result = task.await;
            this.update(cx, |this, cx| {
                this.downloading_model = false;
                match result {
                    Ok(path) => {
                        this.model_status = CutoutModelStatus::Ready(path);
                        this.cutout = true;
                    }
                    Err(err) => {
                        this.error = Some(format!("Không tải được mô hình AI: {err}").into());
                    }
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn save(&mut self, send_immediately: bool, window: &mut Window, cx: &mut Context<Self>) {
        let Some(path) = self.source_path.clone() else {
            self.error = Some("Vui lòng chọn một ảnh trước.".into());
            cx.notify();
            return;
        };
        if self.saving {
            return;
        }
        self.saving = true;
        self.error = None;
        let style = self.style();
        let raw_name = self.name_input.read(cx).value().to_string();
        let fallback_name = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("Sticker")
            .to_string();
        let name = if raw_name.trim().is_empty() { fallback_name } else { raw_name };
        cx.notify();

        let task = cx.background_executor().spawn(async move {
            let source = image::open(&path)?;
            let rendered = render_sticker(&source, &style, &OnDemandOnnxCutout)?;
            let sticker = CustomStickerStore::default_location().save_png(
                &rendered.png_bytes,
                rendered.width,
                rendered.height,
                &name,
                Vec::new(),
                style,
                None,
            )?;
            Ok::<CustomSticker, anyhow::Error>(sticker)
        });

        let session = self.session.clone();
        cx.spawn_in(window, async move |this, cx| {
            let result = task.await;
            this.update_in(cx, |this, window, cx| {
                this.saving = false;
                match result {
                    Ok(sticker) => {
                        if send_immediately {
                            session.update(cx, |s, cx| s.send_media(MediaPick::CustomSticker(sticker), cx));
                        }
                        (this.on_close)(window, cx);
                    }
                    Err(err) => {
                        this.error = Some(format!("Không lưu được sticker: {err}").into());
                        cx.notify();
                    }
                }
            })
            .ok();
        })
        .detach();
    }
}

impl Render for CustomStickerStudio {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let model_mb = DEFAULT_ONNX_MODEL_APPROX_BYTES as f64 / 1_000_000.0;
        let selected_label = self
            .source_path
            .as_ref()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
            .unwrap_or("Chưa chọn ảnh")
            .to_owned();

        let model_row = match &self.model_status {
            CutoutModelStatus::Ready(_) => div()
                .text_size(px(11.5))
                .text_color(colors.accent_text)
                .child("Mô hình AI u2netp.onnx: Sẵn sàng"),
            CutoutModelStatus::NotDownloaded => div()
                .flex()
                .items_center()
                .justify_between()
                .gap_2()
                .child(
                    div()
                        .text_size(px(11.5))
                        .text_color(colors.text_muted)
                        .child(format!("Chưa có mô hình AI (~{model_mb:.1} MB)")),
                )
                .child(
                    Button::new("download-onnx-model")
                        .outline()
                        .label(if self.downloading_model { "Đang tải..." } else { "Tải u2netp.onnx" })
                        .disabled(self.downloading_model)
                        .on_click(cx.listener(|this, _, _, cx| this.download_model(cx))),
                ),
        };

        glass(px(14.), cx)
            .w(px(332.))
            .p_3p5()
            .flex()
            .flex_col()
            .gap_3()
            .text_color(colors.text)
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_size(px(15.)).font_weight(FontWeight::SEMIBOLD).child("Tạo sticker"))
                    .child(
                        close_button("custom-studio-close", cx)
                            .on_click(cx.listener(|this, _, window, cx| (this.on_close)(window, cx))),
                    ),
            )
            .child(
                div()
                    .p_3()
                    .rounded(px(10.))
                    .bg(colors.field)
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(div().text_size(px(12.5)).truncate().child(selected_label))
                    .child(
                        Button::new("custom-studio-pick")
                            .outline()
                            .label("Chọn ảnh…")
                            .on_click(cx.listener(|this, _, _, cx| this.pick_image(cx))),
                    ),
            )
            .child(Input::new(&self.name_input))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        Button::new("custom-studio-cutout")
                            .ghost()
                            .rounded(px(999.))
                            .bg(if self.cutout { colors.selected } else { colors.field })
                            .text_color(if self.cutout { colors.accent_text } else { colors.text })
                            .label(if self.cutout { "✓ Tách nền AI" } else { "Tách nền AI" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.cutout = !this.cutout;
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("custom-studio-shadow")
                            .ghost()
                            .rounded(px(999.))
                            .bg(if self.shadow { colors.selected } else { colors.field })
                            .text_color(if self.shadow { colors.accent_text } else { colors.text })
                            .label(if self.shadow { "✓ Bóng đổ" } else { "Bóng đổ" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.shadow = !this.shadow;
                                cx.notify();
                            })),
                    ),
            )
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_size(px(12.)).child(format!("Viền trắng: {} px", self.outline_width)))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_1()
                            .child(Button::new("outline-minus").ghost().label("-").on_click(cx.listener(|this, _, _, cx| {
                                this.outline_width = (this.outline_width - 2).max(0);
                                cx.notify();
                            })))
                            .child(Button::new("outline-plus").ghost().label("+").on_click(cx.listener(|this, _, _, cx| {
                                this.outline_width = (this.outline_width + 2).min(16);
                                cx.notify();
                            }))),
                    ),
            )
            .child(model_row)
            .when_some(self.error.clone(), |this, err| {
                this.child(div().text_size(px(11.5)).text_color(colors.danger).child(err))
            })
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_end()
                    .gap_2()
                    .when(self.saving, |this| this.child(Spinner::new().small()))
                    .child(
                        Button::new("custom-studio-save")
                            .outline()
                            .label("Lưu")
                            .disabled(self.saving)
                            .on_click(cx.listener(|this, _, window, cx| this.save(false, window, cx))),
                    )
                    .child(
                        Button::new("custom-studio-save-send")
                            .primary()
                            .label("Lưu & Gửi")
                            .disabled(self.saving)
                            .on_click(cx.listener(|this, _, window, cx| this.save(true, window, cx))),
                    ),
            )
    }
}
