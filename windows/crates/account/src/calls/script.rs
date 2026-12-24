//! Page scripts. Only visible, labelled controls are read or clicked.
use serde::Deserialize;

/// Shared by the snapshot and by key presses.
const HELPERS: &str = r#"
const visible = el => {
  const r = el.getBoundingClientRect();
  return r.width > 0 && r.height > 0 && !el.disabled && el.getAttribute('aria-disabled') !== 'true';
};
const labelledByText = el => {
  const ids = (el.getAttribute('aria-labelledby') || '').trim().split(/\s+/).filter(Boolean);
  return ids.map(id => document.getElementById(id)?.textContent || '').join(' ');
};
const label = el => (el.getAttribute('aria-label') || labelledByText(el) || el.getAttribute('title') || el.innerText || '').trim().toLowerCase().replace(/\s+/g, ' ');
const buttons = root => [...root.querySelectorAll('button, [role="button"], a[role="button"]')].filter(visible);
const names = {
  accept: ['accept', 'answer', 'accept call', 'answer call', 'answer audio call', 'answer video call', 'chấp nhận', 'trả lời', 'nhận cuộc gọi'],
  decline: ['decline', 'reject', 'decline call', 'reject call', 'từ chối', 'từ chối cuộc gọi'],
  audio: ['audio call', 'voice call', 'call', 'start audio call', 'start voice call', 'start a voice call', 'start an audio call', 'gọi thoại', 'gọi điện', 'gọi', 'cuộc gọi thoại', 'cuộc gọi âm thanh', 'bắt đầu gọi thoại', 'bắt đầu cuộc gọi thoại'],
  video: ['video call', 'video chat', 'start video call', 'start video chat', 'start a video call', 'gọi video', 'cuộc gọi video', 'bắt đầu gọi video', 'bắt đầu cuộc gọi video'],
  mic: ['mute', 'unmute', 'mute audio', 'unmute audio', 'mute microphone', 'unmute microphone', 'tắt micrô', 'bật micrô', 'tắt tiếng', 'bật tiếng'],
  camera: ['turn off camera', 'turn on camera', 'turn off video', 'turn on video', 'stop video', 'start video', 'camera off', 'camera on', 'tắt camera', 'bật camera', 'tắt video', 'bật video'],
  end: ['end call', 'end audio call', 'end video call', 'leave call', 'hang up', 'kết thúc cuộc gọi', 'rời cuộc gọi', 'rời khỏi cuộc gọi', 'cúp máy']
};
const matchName = (text, list) => list.some(n => text === n || text.startsWith(n + ' ') || (n.length >= 4 && text.includes(n)));
const find = (items, name) => items.find(el => names[name].includes(label(el))) || items.find(el => matchName(label(el), names[name]));
const dialogs = [...document.querySelectorAll('[role="dialog"], dialog[open]')].filter(visible);
const ringing = dialogs.find(d => find(buttons(d), 'accept') && find(buttons(d), 'decline'));
"#;

/// What the page shows right now.
#[derive(Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Snapshot {
    pub incoming: bool,
    pub incoming_video: bool,
    pub muted: bool,
    pub camera_off: bool,
    pub end: bool,
    pub on_call_url: bool,
    pub audio: bool,
    pub video: bool,
}

pub fn snapshot() -> String {
    format!(
        r#"(() => {{ {HELPERS}
return {{ incoming: !!ringing, incomingVideo: !!ringing && /video/i.test(ringing.innerText + ' ' + buttons(ringing).map(label).join(' ')),
  muted: buttons(document).some(el => matchName(label(el), ['unmute', 'unmute audio', 'unmute microphone', 'bật micrô', 'bật tiếng'])),
  cameraOff: buttons(document).some(el => matchName(label(el), ['turn on camera', 'turn on video', 'start video', 'camera on', 'bật camera', 'bật video'])),
  end: !!find(buttons(document), 'end'),
  onCallUrl: /\/(groupcall|videocall|call)\//i.test(location.pathname),
  audio: !!find(buttons(document), 'audio'), video: !!find(buttons(document), 'video') }};
}})()"#
    )
}

/// A control of the web client that the window can press.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    Accept,
    Decline,
    Audio,
    Video,
    Mic,
    Camera,
    End,
}

/// Resolves to `true` when the control was found and clicked.
pub fn press(action: Action) -> String {
    let name = match action {
        Action::Accept => "accept",
        Action::Decline => "decline",
        Action::Audio => "audio",
        Action::Video => "video",
        Action::Mic => "mic",
        Action::Camera => "camera",
        Action::End => "end",
    };
    let target = match action {
        Action::Accept | Action::Decline => "ringing && find(buttons(ringing), name)",
        _ => "find(buttons(document), name)",
    };
    format!(
        r#"(() => {{ {HELPERS}
const name = '{name}';
const target = {target};
if (!target) return false;
target.click();
return true;
}})()"#
    )
}

/// Shows only the call's videos, filling the view. Resolves to `true` once there is one.
pub const VIDEO_LAYOUT: &str = r#"(() => {
const videos = [...document.querySelectorAll('video')].filter(v => v.videoWidth > 0 && v.getClientRects().length);
const area = v => { const r = v.getBoundingClientRect(); return r.width * r.height; };
const remote = videos.find(v => !v.muted) || videos.slice().sort((a, b) => area(b) - area(a))[0];
if (!remote) return false;
let style = document.getElementById('native-call-video-style');
if (!style) {
  style = document.createElement('style');
  style.id = 'native-call-video-style';
  document.head.appendChild(style);
}
videos.forEach(v => v.setAttribute('data-native-call-video', v === remote ? 'remote' : 'self'));
style.textContent = 'html,body{background:#151515!important} body *{visibility:hidden!important}' +
  'video[data-native-call-video]{visibility:visible!important;position:fixed!important;z-index:2147483646!important;margin:0!important}' +
  'video[data-native-call-video="remote"]{inset:0!important;width:100vw!important;height:100vh!important;object-fit:contain!important}' +
  'video[data-native-call-video="self"]{inset:16px 16px auto auto!important;width:22vw!important;height:25vh!important;object-fit:cover!important}';
return true;
})()"#;

pub const CLEAR_VIDEO_LAYOUT: &str = r#"(() => {
document.getElementById('native-call-video-style')?.remove();
document.querySelectorAll('[data-native-call-video]').forEach(v => v.removeAttribute('data-native-call-video'));
return true;
})()"#;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_fields_match_the_script() {
        let parsed: Snapshot = serde_json::from_str(r#"{"incomingVideo":true,"onCallUrl":true,"cameraOff":true}"#)
            .expect("valid snapshot");
        assert!(parsed.incoming_video && parsed.on_call_url && parsed.camera_off);
        let script = snapshot();
        assert!(["incomingVideo:", "onCallUrl:", "cameraOff:"].iter().all(|field| script.contains(field)));
    }
}
