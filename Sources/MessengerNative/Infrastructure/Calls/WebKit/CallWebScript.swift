import Foundation

/// Runs in WebKit's isolated client world. Only visible, labeled controls are used.
enum CallWebScript {
    private static let helpers = #"""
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
    const onCallURL = /\/(groupcall|videocall|call)\//i.test(location.pathname);
    const dialogs = [...document.querySelectorAll('[role="dialog"], dialog[open]')].filter(visible);
    const ringing = dialogs.find(d => find(buttons(d), 'accept') && find(buttons(d), 'decline'));
    """#

    static let snapshot = helpers + #"""
    return { incoming: !!ringing, incomingVideo: !!ringing && /video/i.test(ringing.innerText + ' ' + buttons(ringing).map(label).join(' ')),
      muted: buttons(document).some(el => matchName(label(el), ['unmute', 'unmute audio', 'unmute microphone', 'bật micrô', 'bật tiếng'])),
      cameraOff: buttons(document).some(el => matchName(label(el), ['turn on camera', 'turn on video', 'start video', 'camera on', 'bật camera', 'bật video'])),
      end: !!find(buttons(document), 'end'),
      onCallURL: onCallURL,
      audio: !!find(buttons(document), 'audio'), video: !!find(buttons(document), 'video') };
    """#

    static let action = helpers + #"""
    let target = null;
    if (action === 'accept' || action === 'decline') {
      target = ringing && find(buttons(ringing), action);
    } else if (['audio', 'video', 'end', 'mic', 'camera'].includes(action)) {
      target = find(buttons(document), action);
    }
    if (!target) return false;
    target.click();
    return true;
    """#

    static let diagnostics = helpers + #"""
    const kw = /(call|gọi|video|audio|voice|pin|continue|tiếp tục|join|tham gia|end|hang|unsupported|browser|trình duyệt)/i;
    const allLabels = [...document.querySelectorAll('button, [role="button"], a[role="button"]')]
      .map(el => ({ l: label(el), d: el.disabled || el.getAttribute('aria-disabled') === 'true' }))
      .filter(x => x.l && kw.test(x.l))
      .slice(0, 15)
      .map(x => (x.d ? '[disabled] ' : '') + x.l.slice(0, 40));
    return JSON.stringify({
      path: location.pathname,
      ready: document.readyState,
      dialogs: dialogs.length,
      videos: document.querySelectorAll('video').length,
      audio: !!find(buttons(document), 'audio'),
      video: !!find(buttons(document), 'video'),
      end: !!find(buttons(document), 'end'),
      labels: allLabels
    });
    """#

    static let videoLayout = #"""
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
    """#

    static let clearVideoLayout = #"""
    document.getElementById('native-call-video-style')?.remove();
    document.querySelectorAll('[data-native-call-video]').forEach(v => v.removeAttribute('data-native-call-video'));
    return true;
    """#
}
