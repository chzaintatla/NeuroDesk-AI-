// Media Controller (Phase 11): universal HTML5 <video> / <audio> controller with YouTube adapter on top.
// Self-contained functions run inside web pages via chrome.scripting.executeScript.

export function mediaStatus() {
  const isYouTube = location.hostname.includes('youtube.com');
  const video = document.querySelector('video') || document.querySelector('audio');
  
  if (!video) {
    return { ok: false, has_media: false, error: 'No HTML5 video or audio found on this page.' };
  }

  let title = document.title.replace(/\s*-\s*YouTube$/i, '').trim();
  if (isYouTube) {
    const ytTitle = document.querySelector('h1.ytd-watch-metadata, #title h1, .ytp-title-link');
    if (ytTitle && ytTitle.innerText) title = ytTitle.innerText.trim();
  }

  const adPlaying = isYouTube && !!document.querySelector('.ad-showing, .ytp-ad-player-overlay, .ytp-ad-text');
  const canSkipAd = isYouTube && !!document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern');

  return {
    ok: true,
    has_media: true,
    title,
    playing: !video.paused && !video.ended && video.readyState > 2,
    paused: video.paused,
    ended: video.ended,
    currentTime: Math.round(video.currentTime),
    duration: Math.round(video.duration || 0),
    volume: Math.round(video.volume * 100),
    muted: video.muted,
    playbackRate: video.playbackRate,
    isYouTube,
    adPlaying,
    canSkipAd,
    url: location.href,
  };
}

export function mediaControl(command, arg) {
  const isYouTube = location.hostname.includes('youtube.com');
  const video = document.querySelector('video') || document.querySelector('audio');
  
  if (!video) {
    return { ok: false, error: 'No media player found on this page.' };
  }

  const fireKey = (key, code, keyCode, shift = false) => {
    const opts = { key, code, keyCode, which: keyCode, bubbles: true, cancelable: true, shiftKey: shift };
    video.dispatchEvent(new KeyboardEvent('keydown', opts));
    video.dispatchEvent(new KeyboardEvent('keyup', opts));
    document.dispatchEvent(new KeyboardEvent('keydown', opts));
    document.dispatchEvent(new KeyboardEvent('keyup', opts));
  };

  try {
    switch (command) {
      case 'play':
        if (isYouTube) {
          if (video.paused) fireKey('k', 'KeyK', 75);
        } else {
          video.play();
        }
        break;

      case 'pause':
        if (isYouTube) {
          if (!video.paused) fireKey('k', 'KeyK', 75);
        } else {
          video.pause();
        }
        break;

      case 'play_pause':
      case 'toggle':
        if (isYouTube) {
          fireKey('k', 'KeyK', 75);
        } else {
          if (video.paused) video.play(); else video.pause();
        }
        break;

      case 'mute':
        if (isYouTube) {
          if (!video.muted) fireKey('m', 'KeyM', 77);
        } else {
          video.muted = true;
        }
        break;

      case 'unmute':
        if (isYouTube) {
          if (video.muted) fireKey('m', 'KeyM', 77);
        } else {
          video.muted = false;
        }
        break;

      case 'toggle_mute':
        if (isYouTube) {
          fireKey('m', 'KeyM', 77);
        } else {
          video.muted = !video.muted;
        }
        break;

      case 'volume': {
        const val = Math.max(0, Math.min(100, Number(arg) || 50));
        video.volume = val / 100;
        video.muted = false;
        break;
      }

      case 'volume_up':
        if (isYouTube) {
          fireKey('ArrowUp', 'ArrowUp', 38);
        } else {
          video.volume = Math.min(1.0, video.volume + 0.1);
        }
        break;

      case 'volume_down':
        if (isYouTube) {
          fireKey('ArrowDown', 'ArrowDown', 40);
        } else {
          video.volume = Math.max(0.0, video.volume - 0.1);
        }
        break;

      case 'seek': {
        const target = Number(arg);
        if (!isNaN(target)) {
          video.currentTime = Math.max(0, Math.min(video.duration || Infinity, target));
        }
        break;
      }

      case 'seek_forward':
        if (isYouTube) {
          fireKey('l', 'KeyL', 76); // 10s forward on YouTube
        } else {
          video.currentTime = Math.min(video.duration || Infinity, video.currentTime + (Number(arg) || 10));
        }
        break;

      case 'seek_backward':
        if (isYouTube) {
          fireKey('j', 'KeyJ', 74); // 10s backward on YouTube
        } else {
          video.currentTime = Math.max(0, video.currentTime - (Number(arg) || 10));
        }
        break;

      case 'speed': {
        const rate = Number(arg) || 1.0;
        video.playbackRate = Math.max(0.25, Math.min(4.0, rate));
        break;
      }

      case 'fullscreen':
        if (isYouTube) {
          fireKey('f', 'KeyF', 70);
        } else {
          if (document.fullscreenElement) {
            document.exitFullscreen().catch(() => {});
          } else {
            video.requestFullscreen().catch(() => {});
          }
        }
        break;

      case 'theatre':
        if (isYouTube) {
          fireKey('t', 'KeyT', 84);
        }
        break;

      case 'captions':
        if (isYouTube) {
          fireKey('c', 'KeyC', 67);
        } else {
          const tracks = video.textTracks;
          for (let i = 0; i < tracks.length; i++) {
            tracks[i].mode = tracks[i].mode === 'showing' ? 'hidden' : 'showing';
          }
        }
        break;

      case 'next_video':
        if (isYouTube) {
          fireKey('N', 'KeyN', 78, true); // Shift+N
        }
        break;

      case 'prev_video':
        if (isYouTube) {
          fireKey('P', 'KeyP', 80, true); // Shift+P
        }
        break;

      case 'skip_ad': {
        if (!isYouTube) return { ok: false, error: 'Skip ad is only applicable to YouTube.' };
        const btn = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytp-ad-overlay-close-button');
        if (btn) {
          btn.click();
          return { ok: true, skipped: true, message: 'Ad skipped.' };
        }
        return { ok: true, skipped: false, message: 'No skippable ad active right now.' };
      }

      case 'like': {
        if (!isYouTube) return { ok: false, error: 'Like is for YouTube videos.' };
        const likeBtn = document.querySelector('like-button-view-model button, #segmented-like-button button, .ytd-toggle-button-renderer:has(.yt-icon)');
        if (likeBtn) {
          likeBtn.click();
          return { ok: true, action: 'like' };
        }
        return { ok: false, error: 'Like button not found.' };
      }

      case 'subscribe': {
        if (!isYouTube) return { ok: false, error: 'Subscribe is for YouTube channels.' };
        const subBtn = document.querySelector('#subscribe-button button, ytd-subscribe-button-renderer button');
        if (subBtn) {
          subBtn.click();
          return { ok: true, action: 'subscribe' };
        }
        return { ok: false, error: 'Subscribe button not found.' };
      }

      default:
        return { ok: false, error: `Unknown media command: ${command}` };
    }

    return mediaStatus();
  } catch (err) {
    return { ok: false, error: String(err && err.message || err) };
  }
}
