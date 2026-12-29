//! Round avatar with image, initials fallback, group layout and provider mark.
use gpui_kit::component::skeleton::Skeleton;
use gpui_kit::*;
use messenger_core::model::{ConversationAvatarMember, ProviderId};
use messenger_store::media::MediaFetcher;
use unicode_segmentation::UnicodeSegmentation as _;

use crate::emoji::EmojiText;
use crate::mask::{Cut, TONES};
use crate::media::cache::{self, Request};
use crate::media::decode::{Shape, Variant};
use crate::provider_logo;
use crate::raster::{RasterKey, device_px, paint_round};

/// Provider mark relative to the avatar: size, and centre from the top-left corner.
const MARK_SIZE: f32 = 0.48;
const MARK_CENTER: f32 = 0.2;
const MARK_GAP: Pixels = px(2.);

/// Face size and centres in a group avatar of two or three people.
const FACE_SIZE: f32 = 0.62;
const TWO_FACES: &[[f32; 2]] = &[[0.34, 0.34], [0.66, 0.66]];
const THREE_FACES: &[[f32; 2]] = &[[0.5, 0.31], [0.3, 0.69], [0.7, 0.69]];

#[derive(IntoElement)]
pub struct Avatar {
    title: SharedString,
    url: Option<SharedString>,
    members: Vec<ConversationAvatarMember>,
    size: Pixels,
    provider: Option<ProviderId>,
    fetcher: Option<MediaFetcher>,
}

impl Avatar {
    pub fn new(title: impl Into<SharedString>, size: impl Into<Pixels>) -> Self {
        Self { title: title.into(), url: None, members: Vec::new(), size: size.into(), provider: None, fetcher: None }
    }
    pub fn url(mut self, url: Option<impl Into<SharedString>>) -> Self {
        self.url = url.map(Into::into);
        self
    }
    /// Members shown as overlapping faces when the group has no photo of its own.
    pub fn members(mut self, members: Option<Vec<ConversationAvatarMember>>) -> Self {
        self.members = members.unwrap_or_default();
        self
    }
    /// Small provider logo in the top-left corner, set apart by a see-through gap. The bottom-right
    /// corner stays free for the online dot.
    pub fn provider_mark(mut self, provider: ProviderId) -> Self {
        self.provider = Some(provider);
        self
    }
    pub fn fetcher(mut self, fetcher: MediaFetcher) -> Self {
        self.fetcher = Some(fetcher);
        self
    }
}

/// One round picture inside the avatar, in device pixels.
#[derive(Clone, Copy)]
struct Place {
    x: i32,
    y: i32,
    px: u32,
}

impl Place {
    fn centered(center: [f32; 2], px: u32, avatar_px: u32) -> Self {
        let origin = |center: f32| (avatar_px as f32 * center - px as f32 / 2.).round() as i32;
        Self { x: origin(center[0]), y: origin(center[1]), px }
    }
}

impl RenderOnce for Avatar {
    fn render(self, window: &mut Window, cx: &mut App) -> impl IntoElement {
        let scale = window.scale_factor();
        let avatar_px = device_px(self.size, window);
        let has_photo = self.url.as_ref().is_some_and(|url| !url.is_empty());
        let mut members = self.members;
        members.truncate(3);
        let mut people: Vec<(SharedString, Option<SharedString>)> = if has_photo || members.is_empty() {
            vec![(self.title, self.url)]
        } else {
            members.into_iter().map(|member| (member.name.into(), Some(member.avatar_url.into()))).collect()
        };
        for (_, url) in &mut people {
            url.take_if(|url| url.is_empty());
        }

        let centers = match people.len() {
            1 => &[],
            2 => TWO_FACES,
            _ => THREE_FACES,
        };
        let face_px = (avatar_px as f32 * FACE_SIZE).round() as u32;
        let mut places: Vec<_> = centers.iter().map(|center| Place::centered(*center, face_px, avatar_px)).collect();
        if places.is_empty() {
            places.push(Place { x: 0, y: 0, px: avatar_px });
        }
        let mark = self.provider.map(|provider| {
            let px = (avatar_px as f32 * MARK_SIZE).round() as u32;
            (provider, Place::centered([MARK_CENTER; 2], px, avatar_px))
        });

        let avatar = div().relative().flex_none().size(self.size);
        let faces = people.into_iter().enumerate().map(|(ix, (name, url))| {
            let cuts = cuts(&places, ix, mark, scale);
            face(name, url.zip(self.fetcher.as_ref()), self.provider, places[ix], cuts, window, cx)
        });
        let faces: Vec<_> = faces.collect();
        avatar.children(faces).children(mark.map(|(provider, place)| {
            at(place, scale).child(provider_logo(provider, px(place.px as f32 / scale)))
        }))
    }
}

/// What to leave out of a face: the faces overlapping it and the provider mark, each with a gap.
fn cuts(places: &[Place], ix: usize, mark: Option<(ProviderId, Place)>, scale: f32) -> Vec<Cut> {
    let own = places[ix];
    let ring = scale.round() as i32;
    let above = places[ix + 1..].iter().map(|other| {
        let center = |offset: i32| 2 * offset + other.px as i32;
        Cut::Circle { x2: center(other.x - own.x), y2: center(other.y - own.y), diameter: other.px as i32 + 2 * ring }
    });
    let mark = mark.map(|(provider, place)| Cut::Logo {
        provider,
        x: place.x - own.x,
        y: place.y - own.y,
        px: place.px,
        gap: (f32::from(MARK_GAP) * scale).round() as u32,
    });
    above.chain(mark).collect()
}

fn at(place: Place, scale: f32) -> Div {
    let side = px(place.px as f32 / scale);
    div().absolute().left(px(place.x as f32 / scale)).top(px(place.y as f32 / scale)).size(side)
}

fn face(
    name: SharedString,
    photo: Option<(SharedString, &MediaFetcher)>,
    provider: Option<ProviderId>,
    place: Place,
    cuts: Vec<Cut>,
    window: &mut Window,
    cx: &mut App,
) -> Div {
    let scale = window.scale_factor();
    let side = px(place.px as f32 / scale);
    let slot = at(place, scale);
    if let Some((url, fetcher)) = photo {
        let variant = Variant { url, shape: Shape::Face { px: place.px, cuts: cuts.clone() } };
        match cache::request(variant, fetcher, window.current_view(), cx) {
            Request::Ready(decoded) => {
                return slot.child(img(ImageSource::Render(decoded.image)).size(side).rounded_full());
            }
            Request::Loading => return slot.child(Skeleton::new().size(side).rounded_full()),
            Request::Failed => {}
        }
    }
    let tone = tone(&name);
    let disc = canvas(
        |_, _, _| (),
        move |bounds, _, window, cx| {
            let key = |px| match provider {
                Some(provider) => RasterKey::ProviderDisc(provider, px, cuts.clone()),
                None => RasterKey::Disc(tone, px, cuts.clone()),
            };
            paint_round(bounds, key, window, cx);
        },
    );
    let label = div()
        .absolute()
        .inset_0()
        .flex()
        .items_center()
        .justify_center()
        .text_size(side * 0.38)
        .line_height(side)
        .font_weight(FontWeight::MEDIUM)
        .text_color(white())
        .child(EmojiText::new(initials(&name)));
    slot.child(disc.size(side)).child(label)
}

/// First letters of the first two words, as in the Swift app.
fn initials(name: &str) -> String {
    let letters: String = name.split_whitespace().take(2).filter_map(|word| word.graphemes(true).next()).collect();
    if letters.is_empty() { "M".into() } else { letters.to_uppercase() }
}

/// The same name always gets the same colours, on every run.
fn tone(name: &str) -> u8 {
    let hash = name.bytes().fold(0xcbf2_9ce4_8422_2325u64, |hash, byte| (hash ^ byte as u64).wrapping_mul(0x100_0000_01b3));
    ((hash >> 32) % TONES.len() as u64) as u8
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn initials_come_from_the_first_two_words() {
        assert_eq!(initials("Nguyễn Văn An"), "NV");
        assert_eq!(initials("  đức  "), "Đ");
        assert_eq!(initials("e\u{302}\u{301}m bé"), "E\u{302}\u{301}B");
        assert_eq!(initials("👨‍👩‍👧 Gia đình"), "👨‍👩‍👧G");
        assert_eq!(initials(" "), "M");
    }

    #[test]
    fn tones_are_stable_and_varied() {
        let names = ["An", "Bình", "Chi", "Dũng", "Emma", "Phương", "Giang", "Hà", "Liam", "Khánh"];
        let tones: std::collections::HashSet<_> = names.map(tone).into_iter().collect();
        assert!(tones.len() >= 4, "{tones:?}");
        assert_eq!(tone("An"), tone("An"));
    }

    #[test]
    fn faces_are_cut_by_the_faces_above_and_the_mark() {
        let places = [Place { x: 0, y: 0, px: 30 }, Place { x: 16, y: 16, px: 30 }];
        let mark = Some((ProviderId::Zalo, Place { x: -2, y: -2, px: 22 }));
        let logo = |x, y| Cut::Logo { provider: ProviderId::Zalo, x, y, px: 22, gap: 4 };
        assert_eq!(cuts(&places, 0, mark, 2.), [Cut::Circle { x2: 62, y2: 62, diameter: 34 }, logo(-2, -2)]);
        assert_eq!(cuts(&places, 1, mark, 2.), [logo(-18, -18)]);
    }
}
