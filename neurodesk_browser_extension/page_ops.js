// Functions run inside a web page (chrome.scripting.executeScript). Each one is self-contained: Chrome copies
// only the function's own source into the page, so every helper is defined inside it.
//
// They read the page the way assistive technology does (roles, labels, visible text) and act on elements by a
// reference ("nd-12") handed out by snapshot(), never by screen coordinates. Nothing here reads cookies or
// storage. Password and payment fields are never typed into. Page text is returned as data only.

export function snapshot(maxItems) {
  const max = Math.min(Number(maxItems) || 120, 400);
  const sel = 'a[href], button, input:not([type="hidden"]), textarea, select, summary, [role="button"], [role="link"], [role="tab"], [role="checkbox"], [role="radio"], [role="menuitem"], [role="option"], [role="searchbox"], [role="textbox"], [role="combobox"], [role="switch"], [contenteditable="true"]';
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    const st = getComputedStyle(el);
    return r.width > 1 && r.height > 1 && st.visibility !== 'hidden' && st.display !== 'none' && st.opacity !== '0';
  };
  const nameOf = (el) => {
    const label = el.getAttribute('aria-label') || (el.labels && el.labels[0] && el.labels[0].innerText) ||
      (el.getAttribute('aria-labelledby') && document.getElementById(el.getAttribute('aria-labelledby'))?.innerText) ||
      el.getAttribute('title') || el.getAttribute('alt') || el.getAttribute('placeholder') || el.innerText || el.value || '';
    return String(label).replace(/\s+/g, ' ').trim().slice(0, 140);
  };
  const sensitive = (el) => {
    const t = (el.getAttribute('type') || '').toLowerCase();
    const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
    return t === 'password' || ac.startsWith('cc-') || ac === 'one-time-code' || /card.?number|cvv|cvc|iban|otp/i.test(el.name || '');
  };
  let n = 0;
  const items = [];
  document.querySelectorAll('[data-nd-ref]').forEach((el) => el.removeAttribute('data-nd-ref'));
  for (const el of document.querySelectorAll(sel)) {
    if (items.length >= max) break;
    if (!visible(el)) continue;
    const ref = 'nd-' + (++n);
    el.setAttribute('data-nd-ref', ref);
    const tag = el.tagName.toLowerCase();
    items.push({
      ref, tag, role: el.getAttribute('role') || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : tag === 'select' ? 'combobox' : (tag === 'input' || tag === 'textarea') ? 'textbox' : tag),
      name: nameOf(el), type: el.getAttribute('type') || '', href: tag === 'a' ? el.href : undefined,
      disabled: !!el.disabled || el.getAttribute('aria-disabled') === 'true', sensitive: sensitive(el),
      value: (tag === 'input' || tag === 'textarea' || tag === 'select') && !sensitive(el) ? String(el.value || '').slice(0, 80) : undefined,
    });
  }
  return { ok: true, url: location.href, title: document.title, elements: items, more: n >= max };
}

export function guard() {
  // what stands between the user and the page: a CAPTCHA, a sign-in wall, a cookie/consent dialog
  const text = (document.body && document.body.innerText || '').slice(0, 20000).toLowerCase();
  const captcha = !!document.querySelector('iframe[src*="recaptcha"], iframe[src*="hcaptcha"], iframe[src*="captcha"], #captcha, .g-recaptcha, [data-sitekey]') ||
    /unusual traffic|verify you are (a )?human|are you a robot|captcha|made by a human|confirm (that )?you are (a )?human|bots use/.test(text);
  const pw = [...document.querySelectorAll('input[type="password"]')].some((el) => el.getBoundingClientRect().width > 0);
  const login = pw || /sign in to continue|log in to continue|please sign in|please log in/.test(text);
  const consent = !!document.querySelector('[id*="consent" i], [class*="consent" i], [id*="cookie" i][role="dialog"], [aria-label*="cookie" i][role="dialog"]');
  return { ok: true, url: location.href, title: document.title, captcha, login, consent };
}

export function clickRef(ref) {
  const el = document.querySelector('[data-nd-ref="' + CSS.escape(String(ref)) + '"]');
  if (!el) return { ok: false, code: 'stale', error: 'That element is no longer on the page. Look at the page again.' };
  if (el.disabled || el.getAttribute('aria-disabled') === 'true') return { ok: false, code: 'disabled', error: 'That control is disabled.' };
  el.scrollIntoView({ block: 'center' });
  const before = location.href;
  el.click();
  return { ok: true, clicked: (el.getAttribute('aria-label') || el.innerText || el.value || '').trim().slice(0, 140), url_before: before, url: location.href };
}

export function typeRef(ref, text, submit) {
  const el = document.querySelector('[data-nd-ref="' + CSS.escape(String(ref)) + '"]');
  if (!el) return { ok: false, code: 'stale', error: 'That field is no longer on the page. Look at the page again.' };
  const t = (el.getAttribute('type') || '').toLowerCase();
  const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
  if (t === 'password' || ac.startsWith('cc-') || ac === 'one-time-code' || /card.?number|cvv|cvc|iban|otp/i.test(el.name || '')) {
    return { ok: false, code: 'sensitive_field', error: 'NeuroDesk does not type passwords, codes or payment details. Enter them yourself in the browser.' };
  }
  el.scrollIntoView({ block: 'center' });
  el.focus();
  if (el.isContentEditable) {
    el.innerText = String(text);
  } else {
    const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value');
    if (setter && setter.set) setter.set.call(el, String(text)); else el.value = String(text);
  }
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
  if (submit) {
    const form = el.form;
    const enter = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true };
    el.dispatchEvent(new KeyboardEvent('keydown', enter));
    el.dispatchEvent(new KeyboardEvent('keypress', enter));
    el.dispatchEvent(new KeyboardEvent('keyup', enter));
    if (form) { if (form.requestSubmit) form.requestSubmit(); else form.submit(); }
  }
  return { ok: true, typed: true, value: el.isContentEditable ? el.innerText : el.value };
}

export function selectRef(ref, value) {
  const el = document.querySelector('[data-nd-ref="' + CSS.escape(String(ref)) + '"]');
  if (!el || el.tagName !== 'SELECT') return { ok: false, code: 'stale', error: 'That list is no longer on the page.' };
  const want = String(value).toLowerCase();
  const opt = [...el.options].find((o) => o.value.toLowerCase() === want || o.text.trim().toLowerCase() === want) ||
    [...el.options].find((o) => o.text.toLowerCase().includes(want));
  if (!opt) return { ok: false, code: 'no_option', error: 'No such choice. Choices: ' + [...el.options].map((o) => o.text.trim()).slice(0, 20).join(', ') };
  el.value = opt.value;
  el.dispatchEvent(new Event('change', { bubbles: true }));
  return { ok: true, selected: opt.text.trim() };
}

export function scrollPage(direction, amount) {
  const px = Math.min(Number(amount) || window.innerHeight * 0.8, 5000) * (direction === 'up' ? -1 : 1);
  if (direction === 'top') window.scrollTo(0, 0);
  else if (direction === 'bottom') window.scrollTo(0, document.body.scrollHeight);
  else window.scrollBy(0, px);
  return { ok: true, y: Math.round(window.scrollY), height: document.body.scrollHeight };
}

export function pressKey(key) {
  const allowed = ['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'PageUp', 'PageDown', 'Home', 'End', ' '];
  if (!allowed.includes(key)) return { ok: false, code: 'bad_key', error: 'That key is not supported.' };
  const target = document.activeElement || document.body;
  const ev = { key, code: key === ' ' ? 'Space' : key, bubbles: true };
  target.dispatchEvent(new KeyboardEvent('keydown', ev));
  target.dispatchEvent(new KeyboardEvent('keyup', ev));
  return { ok: true };
}

export function extractText(maxChars) {
  const max = Math.min(Number(maxChars) || 15000, 60000);
  const main = document.querySelector('main, article, [role="main"]') || document.body;
  const headings = [...document.querySelectorAll('h1, h2, h3')].map((h) => h.innerText.trim()).filter(Boolean).slice(0, 40);
  const text = (main.innerText || '').replace(/\n{3,}/g, '\n\n').trim();
  return { ok: true, url: location.href, title: document.title, headings, text: text.slice(0, max), truncated: text.length > max };
}

export function extractLinks(maxItems) {
  const max = Math.min(Number(maxItems) || 100, 500);
  const seen = new Set();
  const links = [];
  for (const a of document.querySelectorAll('a[href]')) {
    if (links.length >= max) break;
    const href = a.href;
    if (!/^https?:/.test(href) || seen.has(href)) continue;
    const text = (a.innerText || a.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim();
    if (!text) continue;
    seen.add(href);
    links.push({ text: text.slice(0, 140), url: href });
  }
  return { ok: true, url: location.href, links };
}

export function searchPage(query) {
  const q = String(query || '').toLowerCase().trim();
  if (!q) return { ok: false, code: 'bad_args', error: 'Nothing to look for.' };
  const text = document.body.innerText || '';
  const lower = text.toLowerCase();
  const hits = [];
  let i = lower.indexOf(q);
  while (i !== -1 && hits.length < 20) {
    hits.push(text.slice(Math.max(0, i - 80), i + q.length + 80).replace(/\s+/g, ' ').trim());
    i = lower.indexOf(q, i + q.length);
  }
  return { ok: true, url: location.href, count: hits.length, matches: hits };
}

// ---------------------------------------------------------------- site helpers (read what the site shows)

export function googleResults(maxItems) {
  const max = Math.min(Number(maxItems) || 10, 30);
  const out = [];
  const seen = new Set();
  for (const h3 of document.querySelectorAll('#search a h3, #rso a h3')) {
    const a = h3.closest('a');
    if (!a || !/^https?:/.test(a.href) || a.href.includes('google.com/') || seen.has(a.href)) continue;
    seen.add(a.href);
    const block = a.closest('.MjjYud, .g, [data-hveid]') || a.parentElement;
    const snippet = block ? [...block.querySelectorAll('div[data-sncf], .VwiC3b, span')].map((s) => s.innerText).find((t) => t && t.length > 40) || '' : '';
    out.push({ title: h3.innerText.trim(), url: a.href, domain: new URL(a.href).hostname.replace(/^www\./, ''), snippet: snippet.replace(/\s+/g, ' ').trim().slice(0, 300) });
    if (out.length >= max) break;
  }
  return { ok: true, url: location.href, results: out };
}

// YouTube lazy-loads its <img>, so the tag is often empty; the picture address follows from the video id.
function ytThumb(href) {
  try {
    const id = new URL(href).searchParams.get('v');
    return id ? 'https://i.ytimg.com/vi/' + id + '/hqdefault.jpg' : '';
  } catch (_) { return ''; }
}

export function youtubeResults(maxItems) {
  const max = Math.min(Number(maxItems) || 10, 30);
  const out = [];
  for (const r of document.querySelectorAll('ytd-video-renderer, ytd-rich-item-renderer')) {
    const a = r.querySelector('a#video-title, a#video-title-link');
    if (!a || !a.href || !a.href.includes('/watch')) continue;
    const channel = r.querySelector('ytd-channel-name a, #channel-name a, #channel-name #text');
    const duration = r.querySelector('ytd-thumbnail-overlay-time-status-renderer #text, badge-shape .badge-shape-wiz__text, .yt-badge-shape__text');
    const img = r.querySelector('img');
    const meta = [...r.querySelectorAll('#metadata-line span, .inline-metadata-item')].map((s) => s.innerText.trim()).filter(Boolean);
    out.push({ title: (a.getAttribute('title') || a.innerText).trim(), url: a.href, channel: channel ? channel.innerText.trim() : '',
      duration: duration ? duration.innerText.trim() : '', thumbnail: ytThumb(a.href) || (img && img.src && img.src.startsWith('http') ? img.src : ''), meta: meta.slice(0, 2) });
    if (out.length >= max) break;
  }
  return { ok: true, url: location.href, results: out };
}

export function products(maxItems, maxPrice, minPrice) {
  // 1) product data the page publishes itself (schema.org JSON-LD); 2) visible prices next to a title and link
  const max = Math.min(Number(maxItems) || 15, 50);
  const hi = maxPrice ? Number(maxPrice) : null;
  const lo = minPrice ? Number(minPrice) : null;
  const out = [];
  const seen = new Set();
  const add = (p) => {
    if (!p.title || p.price == null || isNaN(p.price) || seen.has(p.url || p.title)) return;
    if (hi != null && p.price > hi) return;
    if (lo != null && p.price < lo) return;
    seen.add(p.url || p.title);
    out.push(p);
  };
  const walk = (node) => {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) return node.forEach(walk);
    const type = [].concat(node['@type'] || []).join(',');
    if (/Product/i.test(type)) {
      const offer = [].concat(node.offers || [])[0] || {};
      const price = offer.price != null ? Number(String(offer.price).replace(/[^\d.]/g, '')) : (offer.lowPrice != null ? Number(offer.lowPrice) : null);
      add({ title: String(node.name || '').slice(0, 200), price, currency: offer.priceCurrency || '', url: node.url || offer.url || location.href,
        brand: (node.brand && (node.brand.name || node.brand)) || '', availability: String(offer.availability || '').split('/').pop(),
        image: [].concat(node.image || [])[0] || '', merchant: location.hostname.replace(/^www\./, ''), source: 'structured' });
    }
    Object.values(node).forEach((v) => typeof v === 'object' && walk(v));
  };
  for (const s of document.querySelectorAll('script[type="application/ld+json"]')) {
    try { walk(JSON.parse(s.textContent)); } catch (_) {}
  }
  const priceRe = /(Rs\.?|PKR|₨|\$|USD|€|EUR|£|GBP|AED|د\.إ)\s?([\d,]+(?:\.\d{1,2})?)/i;
  const curOf = (sym) => ({ 'rs': 'PKR', 'rs.': 'PKR', 'pkr': 'PKR', '₨': 'PKR', '$': 'USD', 'usd': 'USD', '€': 'EUR', 'eur': 'EUR', '£': 'GBP', 'gbp': 'GBP', 'aed': 'AED', 'د.إ': 'AED' })[sym.toLowerCase()] || sym;
  if (out.length < max) {
    for (const a of document.querySelectorAll('a[href]')) {
      if (out.length >= max) break;
      const card = a.closest('li, article, [data-docid], [data-product-id], .product, [class*="product" i], [class*="item" i]') || a.parentElement;
      if (!card) continue;
      const text = card.innerText || '';
      const m = priceRe.exec(text);
      if (!m) continue;
      const title = (a.getAttribute('title') || a.innerText || card.querySelector('h2, h3, h4')?.innerText || '').replace(/\s+/g, ' ').trim();
      if (title.length < 8 || priceRe.test(title)) continue;
      const img = card.querySelector('img');
      add({ title: title.slice(0, 200), price: Number(m[2].replace(/,/g, '')), currency: curOf(m[1]), url: a.href, brand: '', availability: '',
        image: img && img.src && img.src.startsWith('http') ? img.src : '', merchant: (() => { try { return new URL(a.href).hostname.replace(/^www\./, ''); } catch (_) { return ''; } })(), source: 'visible' });
    }
  }
  return { ok: true, url: location.href, results: out.slice(0, max) };
}

export function flights(maxItems) {
  // Google Flights describes each itinerary in full in its accessible label; that text is returned as shown.
  const max = Math.min(Number(maxItems) || 10, 30);
  const out = [];
  const seen = new Set();
  for (const el of document.querySelectorAll('[aria-label]')) {
    const label = el.getAttribute('aria-label') || '';
    if (label.length < 60 || !/(From|Departs|Leaves)/i.test(label) || !/\d/.test(label) || seen.has(label)) continue;
    const price = /(\d[\d,]*)\s*(Pakistani rupees|US dollars|UAE dirhams|euros|British pounds|rupees|dollars)/i.exec(label) ||
      /(PKR|USD|AED|EUR|GBP|Rs)\s?([\d,]+)/i.exec(label);
    if (!price) continue;
    seen.add(label);
    const amount = Number((price[1].match(/\d/) ? price[1] : price[2]).replace(/,/g, ''));
    const currency = /pakistani|rs|pkr/i.test(price[0]) ? 'PKR' : /us dollar|usd/i.test(price[0]) ? 'USD' : /dirham|aed/i.test(price[0]) ? 'AED' : /euro|eur/i.test(price[0]) ? 'EUR' : /pound|gbp/i.test(price[0]) ? 'GBP' : '';
    const stops = /nonstop/i.test(label) ? 0 : (/(\d+)\s+stops?/i.exec(label) || [])[1];
    const airline = (/flight with ([^.]+?)\./i.exec(label) || [])[1] || '';
    const duration = (/Total duration ([^.]+)\./i.exec(label) || [])[1] || '';
    const link = el.closest('a[href]');
    out.push({ summary: label.slice(0, 500), price: amount, currency, airline, stops: stops === undefined ? null : Number(stops), duration, url: link ? link.href : location.href });
    if (out.length >= max) break;
  }
  return { ok: true, url: location.href, results: out };
}

export function upworkJobs(maxItems) {
  const max = Math.min(Number(maxItems) || 10, 30);
  const out = [];
  const tiles = document.querySelectorAll('article[data-test="JobTile"], [data-test="job-tile-list"] article, section.job-tile, article.job-tile');
  for (const t of tiles) {
    const a = t.querySelector('a[data-test="job-tile-title-link"], h2 a, h3 a, .job-tile-title a');
    if (!a) continue;
    const pick = (q) => { const e = t.querySelector(q); return e ? e.innerText.replace(/\s+/g, ' ').trim() : ''; };
    out.push({
      title: a.innerText.trim(), url: a.href,
      budget: pick('[data-test="job-type-label"], [data-test="is-fixed-price"], [data-test="budget"]'),
      experience: pick('[data-test="experience-level"]'),
      posted: pick('[data-test="job-pubilshed-date"], [data-test="posted-on"], small'),
      skills: [...t.querySelectorAll('[data-test="token"] span, .air3-token span, [data-test="attr-item"]')].map((s) => s.innerText.trim()).filter(Boolean).slice(0, 12),
      description: pick('[data-test="UpCLineClamp JobDescription"] p, [data-test="job-description-text"], .job-description').slice(0, 600),
    });
    if (out.length >= max) break;
  }
  const loginWall = !!document.querySelector('input[type="password"]') || /\/login/.test(location.pathname);
  return { ok: true, url: location.href, results: out, login_required: loginWall && out.length === 0 };
}

export async function media(action, value) {
  // YouTube's own player interface when it is there (runs in the page's world), else the <video> element.
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const player = document.getElementById('movie_player');
  const video = document.querySelector('video');
  if (!player && !video) return { ok: false, code: 'no_media', error: 'There is no video or audio on this page.' };
  const yt = player && typeof player.getPlayerState === 'function';
  const adShowing = () => !!document.querySelector('.ad-showing, .ytp-ad-player-overlay, .ytp-ad-text');
  const skipButton = () => document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button-container button');
  const state = () => {
    const v = document.querySelector('video');
    const data = yt && player.getVideoData ? player.getVideoData() : {};
    return {
      playing: v ? !v.paused && !v.ended : (yt ? player.getPlayerState() === 1 : false),
      volume: yt ? player.getVolume() : Math.round((v ? v.volume : 0) * 100),
      muted: yt ? player.isMuted() : !!(v && v.muted),
      time: v ? Math.round(v.currentTime) : null, duration: v && isFinite(v.duration) ? Math.round(v.duration) : null,
      title: data.title || document.title.replace(/ - YouTube$/, ''), channel: data.author || '',
      speed: v ? v.playbackRate : (yt && player.getPlaybackRate ? player.getPlaybackRate() : 1),
      fullscreen: !!document.fullscreenElement,
      theatre: !!document.querySelector('ytd-watch-flexy[theater], ytd-watch-flexy[theater-requested_]'),
      captions: !![...document.querySelectorAll('.ytp-subtitles-button')].find((b) => b.getAttribute('aria-pressed') === 'true'),
      ad: yt && adShowing(), can_skip_ad: yt && !!skipButton(),
      site: location.hostname.replace(/^www\./, ''),
    };
  };
  if (action === 'toggle') action = state().playing ? 'pause' : 'play';
  try {
    if (action === 'play' || action === 'resume') { if (yt) player.playVideo(); else await video.play(); }
    else if (action === 'pause') { if (yt) player.pauseVideo(); else video.pause(); }
    else if (action === 'mute') { if (yt) player.mute(); else video.muted = true; }
    else if (action === 'unmute') { if (yt) player.unMute(); else video.muted = false; }
    else if (action === 'volume') {
      const pct = Math.max(0, Math.min(100, Number(value)));
      if (yt) { player.unMute(); player.setVolume(pct); } else { video.muted = false; video.volume = pct / 100; }
    } else if (action === 'volume_up' || action === 'volume_down') {
      const now = state().volume;
      const pct = Math.max(0, Math.min(100, now + (action === 'volume_up' ? 1 : -1) * (Number(value) || 10)));
      if (yt) { player.unMute(); player.setVolume(pct); } else { video.muted = false; video.volume = pct / 100; }
    } else if (action === 'seek') {
      const s = Math.max(0, Number(value) || 0);
      if (yt) player.seekTo(s, true); else video.currentTime = s;
    } else if (action === 'next') {
      if (yt && player.nextVideo) player.nextVideo(); else return { ok: false, code: 'unsupported', error: 'This player has no next video.' };
    } else if (action === 'seek_forward' || action === 'seek_back') {
      const by = (Number(value) || 10) * (action === 'seek_forward' ? 1 : -1);
      const now = video ? video.currentTime : player.getCurrentTime();
      const to = Math.max(0, now + by);
      if (yt) player.seekTo(to, true); else video.currentTime = to;
    } else if (action === 'speed') {
      const rate = Math.max(0.25, Math.min(2, Number(value) || 1));
      if (yt && player.setPlaybackRate) player.setPlaybackRate(rate);
      if (video) video.playbackRate = rate;
    } else if (action === 'quality') {
      // YouTube: Settings (gear) > Quality > the wanted line. value: "1080", "720p", "auto" or "highest".
      if (!yt) return { ok: false, code: 'unsupported', error: 'Changing quality is only for YouTube.' };
      const want = String(value || 'auto').toLowerCase();
      const gear = document.querySelector('.ytp-settings-button');
      if (!gear) return { ok: false, code: 'no_button', error: 'The player settings button is not on the page.' };
      const menuOpen = () => !!document.querySelector('.ytp-settings-menu:not([style*="display: none"]) .ytp-panel');
      if (!menuOpen()) gear.click();
      await sleep(400);
      const items = () => [...document.querySelectorAll('.ytp-panel-menu .ytp-menuitem')];
      const q = items().find((i) => /quality/i.test(i.innerText));
      if (!q) { if (menuOpen()) gear.click(); return { ok: false, code: 'no_button', error: 'This video has no quality menu (it may be an ad or live stream).' }; }
      q.click();
      await sleep(400);
      const options = items().map((i) => ({ el: i, label: i.innerText.replace(/\s+/g, ' ').trim() })).filter((o) => /\d+p|auto/i.test(o.label));
      const num = (o) => parseInt((o.label.match(/(\d+)p/) || [])[1] || '0', 10);
      let pick;
      if (want === 'auto') pick = options.find((o) => /^auto/i.test(o.label));
      else if (want === 'highest' || want === 'best') pick = options.filter((o) => num(o)).sort((a, b) => num(b) - num(a))[0];
      else if (want === 'lowest') pick = options.filter((o) => num(o)).sort((a, b) => num(a) - num(b))[0];
      else { const n = parseInt(want, 10); pick = options.find((o) => num(o) === n); }
      const available = options.map((o) => o.label.replace(/\s*\(.*\)|\s*(HD|4K|8K)\b.*$/i, '').trim());
      if (!pick) { gear.click(); return { ok: false, code: 'not_available', error: 'That quality is not offered for this video. Available: ' + available.join(', ') + '.', available }; }
      pick.el.click();
      await sleep(700);
      if (menuOpen()) gear.click();
      return { ok: true, action, verified: true, chosen: pick.label, available, state: state() };
    } else if (action === 'previous') {
      if (yt && player.previousVideo) player.previousVideo(); else return { ok: false, code: 'unsupported', error: 'This player has no previous video.' };
    } else if (action === 'skip_ad') {
      if (!yt) return { ok: false, code: 'unsupported', error: 'Skipping ads is only for YouTube.' };
      const b = skipButton();
      if (!b) return { ok: true, action, verified: true, skipped: false, state: state(), message: adShowing() ? 'The ad cannot be skipped yet (YouTube shows Skip after a few seconds).' : 'There is no ad playing.' };
      b.click();
      await sleep(900);
      return { ok: true, action, verified: !skipButton(), skipped: true, state: state() };
    } else if (action === 'like' || action === 'subscribe') {
      if (!yt) return { ok: false, code: 'unsupported', error: action + ' is only for YouTube.' };
      const b = action === 'like'
        ? document.querySelector('like-button-view-model button, #segmented-like-button button, ytd-toggle-button-renderer#like-button button')
        : document.querySelector('#subscribe-button button, ytd-subscribe-button-renderer button, yt-subscribe-button-view-model button');
      if (!b) return { ok: false, code: 'no_button', error: 'The ' + action + ' button is not on the page (you may not be signed in to YouTube).' };
      const mark = () => b.getAttribute('aria-pressed') || (/subscribed/i.test(b.innerText) ? 'true' : 'false');
      const before = mark();
      b.click();
      await sleep(900);
      return { ok: true, action, verified: before !== mark(), state: state(), note: before === mark() ? 'The page did not show a change. YouTube may need you to sign in.' : undefined };
    } else if (action !== 'state') {
      return { ok: false, code: 'bad_args', error: 'Unknown media action.' };
    }
  } catch (e) {
    return { ok: false, code: 'blocked', error: 'The browser refused (' + (e && e.name || 'error') + '). It may need one click on the page first.', state: state() };
  }
  await sleep(action === 'state' ? 0 : 900);
  const s = state();
  const expect = { play: s.playing, resume: s.playing, pause: !s.playing, mute: s.muted, unmute: !s.muted, speed: Math.abs(s.speed - Math.max(0.25, Math.min(2, Number(value) || 1))) < 0.01 }[action];
  return { ok: true, action, verified: expect === undefined ? true : !!expect, state: s };
}

// DuckDuckGo's plain HTML results (used when Google asks for a CAPTCHA). Links go through a DuckDuckGo redirect; the
// real address is read from it.
export function duckduckgoResults(maxItems) {
  const max = Math.min(Number(maxItems) || 10, 30);
  const out = [];
  const seen = new Set();
  for (const r of document.querySelectorAll('.result, .web-result')) {
    if (r.classList.contains('result--ad')) continue;
    const a = r.querySelector('a.result__a');
    if (!a) continue;
    let url = a.href;
    try {
      const u = new URL(url, location.href);
      if (u.searchParams.get('uddg')) url = decodeURIComponent(u.searchParams.get('uddg'));
    } catch (_) { continue; }
    if (!/^https?:/.test(url) || seen.has(url) || /duckduckgo\.com\/y\.js/.test(url)) continue;
    seen.add(url);
    const sn = r.querySelector('.result__snippet');
    out.push({ title: a.innerText.trim(), url, domain: new URL(url).hostname.replace(/^www\./, ''),
      snippet: sn ? sn.innerText.replace(/\s+/g, ' ').trim().slice(0, 300) : '' });
    if (out.length >= max) break;
  }
  return { ok: true, url: location.href, results: out };
}

export function hoverRef(ref) {
  const el = document.querySelector('[data-nd-ref="' + CSS.escape(String(ref)) + '"]');
  if (!el) return { ok: false, code: 'stale', error: 'That element is no longer on the page.' };
  el.scrollIntoView({ block: 'center' });
  const mouseOver = new MouseEvent('mouseover', { bubbles: true, cancelable: true, view: window });
  const mouseEnter = new MouseEvent('mouseenter', { bubbles: true, cancelable: true, view: window });
  el.dispatchEvent(mouseOver);
  el.dispatchEvent(mouseEnter);
  return { ok: true, hovered: true, ref };
}

export function clickByText(text, tag) {
  const query = String(text || '').trim().toLowerCase();
  if (!query) return { ok: false, code: 'bad_args', error: 'Text to click is required.' };
  const sel = tag ? String(tag).toLowerCase() : 'button, a, [role="button"], span, div, p';
  const candidates = [...document.querySelectorAll(sel)];
  let match = candidates.find((el) => {
    const t = (el.innerText || el.getAttribute('aria-label') || '').trim().toLowerCase();
    return t === query;
  }) || candidates.find((el) => {
    const t = (el.innerText || el.getAttribute('aria-label') || '').trim().toLowerCase();
    return t.includes(query);
  });
  if (!match) return { ok: false, code: 'not_found', error: 'No element found matching text "' + text + '".' };
  match.scrollIntoView({ block: 'center' });
  match.click();
  return { ok: true, clicked: (match.innerText || '').trim().slice(0, 100), url: location.href };
}

export function findOnPage(query) {
  const q = String(query || '').trim().toLowerCase();
  if (!q) return { ok: false, code: 'bad_args', error: 'Query is required.' };
  const text = (document.body && document.body.innerText || '');
  const matches = [];
  let pos = text.toLowerCase().indexOf(q);
  while (pos !== -1 && matches.length < 50) {
    const start = Math.max(0, pos - 40);
    const end = Math.min(text.length, pos + q.length + 40);
    matches.push(text.slice(start, end).replace(/\s+/g, ' '));
    pos = text.toLowerCase().indexOf(q, pos + q.length);
  }
  return { ok: true, query: q, count: matches.length, matches };
}

export function zoomPage(level) {
  const z = Math.max(0.25, Math.min(5.0, Number(level) || 1.0));
  document.body.style.zoom = String(z);
  return { ok: true, zoom: z };
}
