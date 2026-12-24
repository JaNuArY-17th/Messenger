//! In-memory image cache. Nothing is written to disk, because media may be end-to-end encrypted.
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures::FutureExt as _;
use futures::future::Shared;
use gpui_kit::*;
use messenger_store::media::MediaFetcher;

use super::decode::{Decoded, Variant, decode};
use crate::lru::ByteLru;

const IMAGE_BYTES: usize = 48 * 1024 * 1024;
/// Downloaded files, so that another size of the same image needs no new request.
const FILE_BYTES: usize = 16 * 1024 * 1024;
const MAX_FILE_BYTES: usize = 2 * 1024 * 1024;
const MAX_LOADS: usize = 6;
/// Requests beyond this were scrolled past; the oldest are forgotten until shown again.
const MAX_WAITING: usize = 64;
const RETRY_AFTER: Duration = Duration::from_secs(30);

type File = Arc<Vec<u8>>;
type SharedFile = Shared<Task<Result<File, Arc<anyhow::Error>>>>;

pub(crate) enum Request {
    Ready(Decoded),
    Loading,
    Failed,
}

pub(crate) struct MediaCache {
    images: ByteLru<Variant, Decoded>,
    files: ByteLru<SharedString, File>,
    /// Pixel sizes of images seen, kept so that layouts stay put after an image is evicted.
    sizes: HashMap<SharedString, (u32, u32)>,
    failed: HashMap<SharedString, Instant>,
    loading: HashMap<Variant, Load>,
    /// Loads not started yet; the newest go first, since they are what is on screen.
    waiting: Vec<Variant>,
    downloads: HashMap<SharedString, SharedFile>,
    active: usize,
}

struct Load {
    fetcher: MediaFetcher,
    views: HashSet<EntityId>,
    task: Option<Task<()>>,
}

impl Default for MediaCache {
    fn default() -> Self {
        Self {
            images: ByteLru::new(IMAGE_BYTES),
            files: ByteLru::new(FILE_BYTES),
            sizes: HashMap::new(),
            failed: HashMap::new(),
            loading: HashMap::new(),
            waiting: Vec::new(),
            downloads: HashMap::new(),
            active: 0,
        }
    }
}

impl Global for MediaCache {}

/// The image if it is cached. Otherwise starts loading it, and `view` is redrawn when that ends.
pub(crate) fn request(variant: Variant, fetcher: &MediaFetcher, view: EntityId, cx: &mut App) -> Request {
    let cache = cx.default_global::<MediaCache>();
    if let Some(decoded) = cache.images.get(&variant) {
        return Request::Ready(decoded);
    }
    if cache.failed.get(&variant.url).is_some_and(|failed| failed.elapsed() < RETRY_AFTER) {
        return Request::Failed;
    }
    if let Some(load) = cache.loading.get_mut(&variant) {
        load.views.insert(view);
        return Request::Loading;
    }
    let load = Load { fetcher: fetcher.clone(), views: HashSet::from([view]), task: None };
    cache.loading.insert(variant.clone(), load);
    cache.waiting.push(variant);
    if cache.waiting.len() > MAX_WAITING {
        let oldest = cache.waiting.remove(0);
        cache.loading.remove(&oldest);
    }
    start_loads(cx);
    Request::Loading
}

fn start_loads(cx: &mut App) {
    loop {
        let cache = cx.global_mut::<MediaCache>();
        if cache.active >= MAX_LOADS {
            return;
        }
        let Some(variant) = cache.waiting.pop() else { return };
        let Some(load) = cache.loading.get(&variant) else { continue };
        let fetcher = load.fetcher.clone();
        cache.active += 1;
        let file = file(variant.url.clone(), fetcher, cx);
        let task = cx.spawn({
            let variant = variant.clone();
            async move |cx| {
                let decoded = match file.await {
                    Ok(file) => {
                        let shape = variant.shape.clone();
                        cx.background_spawn(async move { decode(&file, &shape) }).await.ok()
                    }
                    Err(_) => None,
                };
                cx.update(|cx| finish(variant, decoded, cx));
            }
        });
        if let Some(load) = cx.global_mut::<MediaCache>().loading.get_mut(&variant) {
            load.task = Some(task);
        }
    }
}

/// The file from the cache, from a download already running, or from a new one.
fn file(url: SharedString, fetcher: MediaFetcher, cx: &mut App) -> SharedFile {
    let cache = cx.global_mut::<MediaCache>();
    if let Some(file) = cache.files.get(&url) {
        return Task::ready(Ok(file)).shared();
    }
    if let Some(download) = cache.downloads.get(&url) {
        return download.clone();
    }
    let download = {
        let url = url.clone();
        cx.background_spawn(async move { fetcher.fetch(&url).await.map(Arc::new).map_err(Arc::new) }).shared()
    };
    cx.global_mut::<MediaCache>().downloads.insert(url, download.clone());
    download
}

fn finish(variant: Variant, decoded: Option<Decoded>, cx: &mut App) {
    let cache = cx.global_mut::<MediaCache>();
    let Some(load) = cache.loading.remove(&variant) else { return };
    cache.active -= 1;
    if let Some(Some(Ok(file))) = cache.downloads.remove(&variant.url).map(|download| download.now_or_never()) {
        cache.keep_file(variant.url.clone(), file);
    }
    let evicted = match decoded {
        Some(decoded) => {
            if cache.sizes.len() >= 10_000 {
                cache.sizes.clear();
            }
            cache.sizes.insert(variant.url.clone(), decoded.natural);
            cache.failed.remove(&variant.url);
            let bytes = decoded.bytes;
            cache.images.insert(variant, decoded, bytes)
        }
        None => {
            cache.failed.insert(variant.url, Instant::now());
            Vec::new()
        }
    };
    for old in evicted {
        cx.drop_image(old.image, None);
    }
    for view in load.views {
        cx.notify(view);
    }
    start_loads(cx);
}

impl MediaCache {
    fn keep_file(&mut self, url: SharedString, file: File) {
        if file.len() <= MAX_FILE_BYTES {
            let bytes = file.len();
            self.files.insert(url, file, bytes);
        }
    }
}

/// Lets a failed image load again right away.
pub(crate) fn retry(url: &SharedString, cx: &mut App) {
    cx.default_global::<MediaCache>().failed.remove(url);
}

/// Pixel size of an image that has been loaded before.
pub fn media_size(url: &str, cx: &App) -> Option<Size<Pixels>> {
    let (width, height) = *cx.try_global::<MediaCache>()?.sizes.get(url)?;
    Some(size(px(width as f32), px(height as f32)))
}

/// Original bytes for saving or opening a file; served from cache when possible.
pub fn media_bytes(url: SharedString, fetcher: MediaFetcher, cx: &App) -> Task<anyhow::Result<File>> {
    cx.spawn(async move |cx| {
        let file = cx.update(|cx| {
            cx.default_global::<MediaCache>();
            file(url.clone(), fetcher, cx)
        });
        let file = file.await;
        cx.update(|cx| {
            let cache = cx.global_mut::<MediaCache>();
            cache.downloads.remove(&url);
            if let Ok(file) = &file {
                cache.keep_file(url, file.clone());
            }
        });
        file.map_err(|error| anyhow::anyhow!("{error:#}"))
    })
}

/// Drops all cached media. Called on sign-out and account switch.
pub fn clear_media_cache(cx: &mut App) {
    // Dropping the loads cancels them, so nothing of the old account arrives later.
    let mut old = std::mem::take(cx.default_global::<MediaCache>());
    let views: HashSet<_> = old.loading.drain().flat_map(|(_, load)| load.views).collect();
    for decoded in old.images.drain() {
        cx.drop_image(decoded.image, None);
    }
    for view in views {
        cx.notify(view);
    }
}
