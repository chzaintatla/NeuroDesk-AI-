// NeuroDesk Browser Email — background service worker.
//
// Keeps one WebSocket to the NeuroDesk agent on this PC (ws://127.0.0.1:8002/ext) and answers its requests by
// working in this profile's open Gmail tabs, the same way the user would: Gmail's own search, its own thread
// view, its own Reply and Send buttons. It reads only what Gmail shows on the page. It has no "cookies"
// permission and never reads cookies, local storage or tokens.

import { searchInPage, threadInPage, replyInPage } from './gmail_page.js';
import * as page from './page_ops.js';
import * as form from './form_ops.js';

const AGENT_URL = 'ws://127.0.0.1:8002/ext';
let ws = null;
let backoff = 2000;
let pingTimer = null;

function browserName() {
  const brands = (navigator.userAgentData && navigator.userAgentData.brands) || [];
  if (brands.some((b) => /Edge/i.test(b.brand))) return 'Edge';
  if (brands.some((b) => /Chrome/i.test(b.brand))) return 'Chrome';
  return 'Browser';
}

async function settings() {
  const s = await chrome.storage.local.get(['install_id', 'pair_code', 'profile_label']);
  if (!s.install_id) {
    s.install_id = crypto.randomUUID();
    await chrome.storage.local.set({ install_id: s.install_id });
  }
  return s;
}

async function setStatus(connected, error) {
  await chrome.storage.local.set({ status: { connected, error: error || null, at: Date.now() } });
}

async function connect() {
  const s = await settings();
  if (!s.pair_code) {
    await setStatus(false, 'Enter the pairing code from the NeuroDesk desktop app.');
    return;
  }
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
  try {
    ws = new WebSocket(AGENT_URL);
  } catch (e) {
    scheduleReconnect();
    return;
  }
  ws.onopen = () => {
    profileEmail().then((email) => ws.send(JSON.stringify({
      type: 'hello', pair_code: s.pair_code, install_id: s.install_id, browser: browserName(),
      profile_label: s.profile_label || '', profile_email: email,
    })));
  };
  ws.onmessage = async (event) => {
    let msg;
    try { msg = JSON.parse(event.data); } catch (_) { return; }
    if (msg.type === 'paired') {
      backoff = 2000;
      await setStatus(true);
      clearInterval(pingTimer);
      // traffic every 20 s keeps the service worker (and so the connection) alive
      pingTimer = setInterval(() => { if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({ type: 'ping' })); }, 20000);
      return;
    }
    if (msg.type === 'pair_failed') {
      await setStatus(false, msg.error || 'Pairing failed.');
      return;
    }
    if (msg.id && msg.op) {
      let result;
      try {
        result = await handle(msg.op, msg.args || {});
      } catch (e) {
        result = friendlyScriptError(e) || { ok: false, code: 'error', error: String(e && e.message || e) };
      }
      if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({ id: msg.id, result }));
    }
  };
  ws.onclose = async () => {
    clearInterval(pingTimer);
    const s2 = await chrome.storage.local.get(['status']);
    if (!s2.status || s2.status.connected) await setStatus(false, 'NeuroDesk is not running on this PC.');
    scheduleReconnect();
  };
  ws.onerror = () => {};
}

function scheduleReconnect() {
  setTimeout(connect, backoff);
  backoff = Math.min(backoff * 2, 60000);
}

// ---------------------------------------------------------------- operations

function accountIndexOf(url) {
  const m = /mail\.google\.com\/mail\/u\/(\d+)/.exec(url || '');
  return m ? Number(m[1]) : null;
}

const EMAIL_IN_TITLE = /([A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)/;

async function gmailTabs() {
  const tabs = await chrome.tabs.query({ url: 'https://mail.google.com/*' });
  const byIndex = new Map();
  for (const t of tabs) {
    const index = accountIndexOf(t.url);
    if (index === null) continue; // a sign-in or other Google page, not an open mailbox
    if (!byIndex.has(index) || t.active) byIndex.set(index, t);
  }
  return byIndex;
}

async function listGmailTabs() {
  const accounts = [];
  for (const [index, tab] of await gmailTabs()) {
    // Gmail puts the signed-in address in its tab title ("Inbox (3) - name@example.com - Gmail").
    // If it is not there, the account is listed as unverified rather than guessed.
    const m = EMAIL_IN_TITLE.exec(tab.title || '');
    accounts.push({ account_index: index, email: m ? m[1].toLowerCase() : null, verified: !!m, tab_title: tab.title || '', signed_in: true });
  }
  return { ok: true, accounts };
}

async function tabFor(accountIndex, expectedEmail) {
  const tab = (await gmailTabs()).get(Number(accountIndex));
  if (!tab) {
    return { error: { ok: false, code: 'session_unavailable', error: `No Gmail tab is open for that account in this profile. Open Gmail for it (mail.google.com/mail/u/${accountIndex}) and try again.` } };
  }
  const m = EMAIL_IN_TITLE.exec(tab.title || '');
  if (expectedEmail && m && m[1].toLowerCase() !== expectedEmail.toLowerCase()) {
    // a different account now sits at this index (signed out / switched): never act on the wrong mailbox
    return { error: { ok: false, code: 'account_changed', error: `This Gmail tab now shows ${m[1]}, not ${expectedEmail}. Choose the account again.` } };
  }
  return { tab };
}

function friendlyScriptError(e) {
  const m = String(e && e.message || e);
  if (/Cannot access contents|must request permission|Cannot access a chrome/i.test(m)) {
    return { ok: false, code: 'site_access', error: 'The NeuroDesk extension is not allowed to read this site. In Chrome open the extensions menu, choose NeuroDesk, set Site access to "On all sites", then try again.' };
  }
  return null;
}

async function inTab(tabId, func, args) {
  try {
    const [res] = await chrome.scripting.executeScript({ target: { tabId }, world: 'ISOLATED', func, args });
    return res && res.result ? res.result : { ok: false, code: 'error', error: 'Gmail did not respond.' };
  } catch (e) {
    return friendlyScriptError(e) || { ok: false, code: 'error', error: String(e && e.message || e).slice(0, 200) };
  }
}

// ---------------------------------------------------------------- general browsing (this profile only)

// The Google account this browser profile is signed in to, as Chrome itself reports it ("" if none or not shared).
async function profileEmail() {
  try {
    const info = await chrome.identity.getProfileUserInfo({ accountStatus: 'ANY' });
    return (info && info.email) || '';
  } catch (_) {
    return '';
  }
}

const SEARCH_URLS = {
  google: 'https://www.google.com/search?q=',
  youtube: 'https://www.youtube.com/results?search_query=',
  shopping: 'https://www.google.com/search?tbm=shop&q=',
  flights: 'https://www.google.com/travel/flights?q=',
  upwork: 'https://www.upwork.com/nx/search/jobs/?q=',
  duckduckgo: 'https://html.duckduckgo.com/html/?q=',
};
const EXTRACTORS = {
  google: (max) => [page.googleResults, [max]],
  youtube: (max) => [page.youtubeResults, [max]],
  shopping: (max, a) => [page.products, [max, a.max_price || null, a.min_price || null]],
  flights: (max) => [page.flights, [max]],
  upwork: (max) => [page.upworkJobs, [max]],
  duckduckgo: (max) => [page.duckduckgoResults, [max]],
};
const WEB_URL = /^https?:\/\/[^\s]+$/i;

function tabInfo(t) {
  return { tab_id: t.id, window_id: t.windowId, url: t.url || t.pendingUrl || '', title: t.title || '', active: !!t.active, pinned: !!t.pinned,
    loading: t.status !== 'complete' };
}

function windowInfo(w) {
  const tabs = w.tabs || [];
  const active = tabs.find((t) => t.active);
  return { window_id: w.id, state: w.state, focused: !!w.focused, tab_count: tabs.length, active_tab_id: active ? active.id : null };
}

// Typed-but-unsent text in a tab (a form being filled in): closing would lose it. Best effort; unknown pages say false.
async function unsavedInput(tabId) {
  const r = await run(tabId, () => ({ ok: true, dirty: [...document.querySelectorAll('input:not([type=hidden]):not([type=search]), textarea')]
    .some((e) => e.type !== 'password' && e.value && e.value !== e.defaultValue && e.value.length > 2) }), []);
  return !!(r.ok && r.dirty);
}

const WINDOW_STATES = { minimize: 'minimized', maximize: 'maximized', restore: 'normal', fullscreen: 'fullscreen' };

async function activeTab(tabId) {
  if (tabId) {
    try { return await chrome.tabs.get(Number(tabId)); } catch (_) { return null; }
  }
  const [t] = await chrome.tabs.query({ active: true, lastFocusedWindow: true, windowType: 'normal' });
  return t || null;
}

// Chrome sometimes swaps a tab for a new one while it navigates (prerendered / instant pages): same tab for the user,
// new id. Follow the swap instead of reporting the tab as closed.
let formTab = null;
const replacedTabs = new Map();
chrome.tabs.onReplaced.addListener((added, removed) => replacedTabs.set(removed, added));
function currentId(tabId) {
  let id = tabId;
  for (let i = 0; i < 5 && replacedTabs.has(id); i++) id = replacedTabs.get(id);
  return id;
}

async function waitLoaded(tabId, ms = 30000) {
  const end = Date.now() + ms;
  await new Promise((r) => setTimeout(r, 300));
  while (Date.now() < end) {
    tabId = currentId(tabId);
    const t = await chrome.tabs.get(tabId).catch(() => null);
    if (!t) {
      await new Promise((r) => setTimeout(r, 300));  // a swap may be reported a moment later
      if (currentId(tabId) !== tabId) continue;
      return { ok: false, code: 'tab_closed', error: 'The tab was closed.' };
    }
    if (t.status === 'complete') return { ok: true, ...tabInfo(t) };
    await new Promise((r) => setTimeout(r, 250));
  }
  const t = await chrome.tabs.get(tabId).catch(() => null);
  // A slow page (heavy search results, ads, trackers) is usable long before 'complete'. With a real address and a
  // title it IS open: report success (slow) instead of failing the whole task.
  if (t && t.url && /^https?:/i.test(t.url) && t.title) return { ok: true, slow: true, ...tabInfo(t) };
  return { ok: false, code: 'timeout', error: 'The page did not finish loading in time.', ...(t ? tabInfo(t) : {}) };
}

async function run(tabId, func, args, world = 'ISOLATED') {
  try {
    const [res] = await chrome.scripting.executeScript({ target: { tabId }, world, func, args });
    return res && res.result ? res.result : { ok: false, code: 'error', error: 'The page did not answer.' };
  } catch (e) {
    const friendly = friendlyScriptError(e);
    if (friendly) return friendly;
    return { ok: false, code: 'not_scriptable', error: 'NeuroDesk cannot work in this tab (' + String(e && e.message || e).slice(0, 120) + '). Browser pages like settings and the Web Store are off limits.' };
  }
}

// ---------------------------------------------------------------- media with trusted input
// Fullscreen, theatre mode and captions only work from a real user gesture, which a script in the page cannot make. For
// those the browser's debugger interface sends a real key / double-click: the "debugging" bar shows only for that moment
// (attach, send, detach). Everything else (play, pause, volume, seek, speed, skip ad ...) runs in the page.
const TRUSTED_MEDIA = { fullscreen: 'f', exit_fullscreen: 'f', theatre: 't', captions: 'c' };
const KEYS = { f: { code: 'KeyF', vk: 70 }, t: { code: 'KeyT', vk: 84 }, c: { code: 'KeyC', vk: 67 }, Escape: { code: 'Escape', vk: 27 } };

async function focusPlayer(tabId) {
  return run(tabId, () => {
    const a = document.activeElement;
    if (a && a !== document.body && (/^(input|textarea|select)$/i.test(a.tagName || '') || a.isContentEditable)) a.blur();
    const target = document.getElementById('movie_player') || document.querySelector('video');
    if (!target) return { ok: false, code: 'no_media', error: 'There is no video or audio on this page.' };
    if (target.focus) target.focus({ preventScroll: true });
    const v = document.querySelector('video');
    const r = (v || target).getBoundingClientRect();
    return { ok: true, yt: !!document.getElementById('movie_player'), x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), fullscreen: !!document.fullscreenElement };
  }, [], 'MAIN');
}

async function trustedInput(tabId, steps) {
  const target = { tabId };
  await chrome.debugger.attach(target, '1.3');
  try {
    for (const s of steps) await chrome.debugger.sendCommand(target, s.method, s.params);
  } finally {
    try { await chrome.debugger.detach(target); } catch (_) {}
  }
}

const keySteps = (k) => ['rawKeyDown', 'keyUp'].map((type) => ({ method: 'Input.dispatchKeyEvent',
  params: { type, key: k, code: KEYS[k].code, windowsVirtualKeyCode: KEYS[k].vk, nativeVirtualKeyCode: KEYS[k].vk } }));

const clickSteps = (x, y, count) => ['mousePressed', 'mouseReleased'].map((type) => ({ method: 'Input.dispatchMouseEvent', params: { type, x, y, button: 'left', clickCount: count } }));

async function mediaOp(tabId, action, value) {
  if (!(action in TRUSTED_MEDIA)) return run(tabId, page.media, [action, value], 'MAIN');
  const before = await run(tabId, page.media, ['state', null], 'MAIN');
  if (!before.ok) return before;
  const want = action === 'exit_fullscreen' ? false : action === 'fullscreen' ? true : null;
  const s0 = before.state || {};
  if (want !== null && s0.fullscreen === want) return { ...before, action, verified: true, note: want ? 'It was already full screen.' : 'It was not full screen.' };
  const f = await focusPlayer(tabId);
  if (!f.ok) return f;
  try {
    if (f.yt) await trustedInput(tabId, keySteps(TRUSTED_MEDIA[action]));
    else if (action === 'fullscreen' || action === 'exit_fullscreen') await trustedInput(tabId, f.fullscreen ? keySteps('Escape') : clickSteps(f.x, f.y, 2));
    else return { ok: false, code: 'unsupported', error: action + ' is only supported on YouTube.' };
  } catch (e) {
    return { ok: false, code: 'debugger_refused', error: 'The browser would not take the key press (' + String(e && e.message || e).slice(0, 100) + '). Another tool may be debugging this tab.' };
  }
  await new Promise((r) => setTimeout(r, 900));
  const after = await run(tabId, page.media, ['state', null], 'MAIN');
  if (!after.ok) return after;
  const s = after.state || {};
  const verified = action === 'fullscreen' ? s.fullscreen === true : action === 'exit_fullscreen' ? s.fullscreen === false
    : action === 'theatre' ? s.theatre !== s0.theatre : s.captions !== s0.captions;
  return { ...after, action, verified };
}

async function withGuard(tabId, result) {
  const g = await run(tabId, page.guard, []);
  return { ...result, guard: g.ok ? { captcha: g.captcha, login: g.login, consent: g.consent } : null };
}

async function browse(op, args) {
  const max = Math.min(Number(args.max) || 10, 50);
  if (op === 'state') {
    const t = await activeTab(args.tab_id);
    if (!t) return { ok: false, code: 'no_tab', error: 'No browser window is open in this profile.' };
    return withGuard(t.id, { ok: true, ...tabInfo(t), profile_email: await profileEmail() });
  }
  if (op === 'list_tabs') {
    const tabs = await chrome.tabs.query({ windowType: 'normal' });
    return { ok: true, tabs: tabs.map(tabInfo) };
  }
  if (op === 'new_tab' || op === 'navigate') {
    const url = String(args.url || '');
    if (url && !WEB_URL.test(url)) return { ok: false, code: 'bad_url', error: 'Only web addresses (http or https) can be opened.' };
    let t;
    if (op === 'new_tab' && args.new_window) t = (await chrome.windows.create({ url: url || 'chrome://newtab', focused: true, state: 'maximized' })).tabs[0];
    else if (op === 'new_tab') t = await chrome.tabs.create({ url: url || 'chrome://newtab', active: !args.background });
    else {
      const cur = await activeTab(args.tab_id);
      t = cur ? await chrome.tabs.update(cur.id, { url, active: true }) : await chrome.tabs.create({ url, active: true });
    }
    if (!url) return { ok: true, ...tabInfo(t) };
    formTab = t.id;  // the form steps that follow (read, fill, attach, next) work in this tab, not in whichever tab is in front later
    const loaded = await waitLoaded(t.id, Number(args.timeout_ms) || 30000);
    return loaded.ok ? withGuard(t.id, loaded) : loaded;
  }
  if (op === 'list_windows') {
    const wins = await chrome.windows.getAll({ populate: true, windowTypes: ['normal'] });
    return { ok: true, windows: wins.map(windowInfo) };
  }
  if (op === 'close_tab' || op === 'close_tabs') {
    // Only tabs: never chrome.windows.remove. If a tab is the last one in its window, a new tab is opened first so the
    // window stays open (Chrome closes a window with its last tab).
    const ids = (op === 'close_tabs' ? (args.tab_ids || []) : [args.tab_id]).map(Number).filter(Boolean);
    if (!ids.length) return { ok: false, code: 'bad_args', error: 'Which tab?' };
    const tabs = (await Promise.all(ids.map((id) => chrome.tabs.get(id).catch(() => null)))).filter(Boolean);
    if (!tabs.length) return { ok: false, code: 'no_tab', error: 'That tab is not open any more.' };
    if (!args.force) {
      const dirty = [];
      for (const t of tabs) if (await unsavedInput(t.id)) dirty.push(tabInfo(t));
      if (dirty.length) return { ok: false, code: 'unsaved_input', error: 'Text has been typed in that tab and would be lost.', tabs: dirty };
    }
    const byWindow = {};
    for (const t of tabs) (byWindow[t.windowId] = byWindow[t.windowId] || []).push(t.id);
    let replacement = null;
    for (const [wid, closing] of Object.entries(byWindow)) {
      const all = await chrome.tabs.query({ windowId: Number(wid) });
      if (all.every((t) => closing.includes(t.id)) && args.keep_window !== false) {
        replacement = await chrome.tabs.create({ windowId: Number(wid), url: 'chrome://newtab', active: true });
      }
    }
    await chrome.tabs.remove(tabs.map((t) => t.id));
    await new Promise((r) => setTimeout(r, 200));
    const still = (await Promise.all(tabs.map((t) => chrome.tabs.get(t.id).then(() => t.id).catch(() => null)))).filter(Boolean);
    const left = await chrome.tabs.query({ windowType: 'normal' });
    return { ok: still.length === 0, verified: still.length === 0, closed: tabs.map(tabInfo), not_closed: still,
      replacement_tab_id: replacement ? replacement.id : null, tabs: left.map(tabInfo) };
  }
  if (op === 'duplicate_tab') {
    const t = await chrome.tabs.duplicate(Number(args.tab_id)).catch(() => null);
    return t ? { ok: true, ...tabInfo(t) } : { ok: false, code: 'no_tab', error: 'That tab is not open any more.' };
  }
  if (op === 'pin_tab' || op === 'unpin_tab') {
    const t = await chrome.tabs.update(Number(args.tab_id), { pinned: op === 'pin_tab' }).catch(() => null);
    return t ? { ok: t.pinned === (op === 'pin_tab'), verified: true, ...tabInfo(t) } : { ok: false, code: 'no_tab', error: 'That tab is not open any more.' };
  }
  if (op === 'restore_closed_tab') {
    if (!chrome.sessions) return { ok: false, code: 'unsupported', error: 'This browser does not let extensions reopen closed tabs.' };
    const [recent] = await chrome.sessions.getRecentlyClosed({ maxResults: 1 });
    if (!recent) return { ok: false, code: 'nothing_closed', error: 'No recently closed tab to reopen.' };
    const restored = await chrome.sessions.restore((recent.tab || recent.window).sessionId);
    const t = restored.tab || (restored.window && restored.window.tabs && restored.window.tabs[0]);
    return t ? { ok: true, ...tabInfo(t) } : { ok: true };
  }
  if (op === 'get_window_state' || op === 'window' || op === 'close_window' || op === 'focus_window') {
    let w;
    try {
      w = args.window_id ? await chrome.windows.get(Number(args.window_id), { populate: true }) : await chrome.windows.getLastFocused({ populate: true, windowTypes: ['normal'] });
    } catch (_) { w = null; }
    if (!w) return { ok: false, code: 'no_window', error: 'That browser window is not open any more.' };
    if (op === 'get_window_state') return { ok: true, ...windowInfo(w) };
    if (op === 'focus_window') return { ok: true, ...windowInfo(await chrome.windows.update(w.id, { focused: true, ...(w.state === 'minimized' ? { state: 'normal' } : {}) })) };
    if (op === 'close_window') {
      await chrome.windows.remove(w.id);
      const gone = await chrome.windows.get(w.id).then(() => false).catch(() => true);
      return { ok: gone, verified: gone, closed_window_id: w.id, closed_tab_count: (w.tabs || []).length };
    }
    // op === 'window': minimize / maximize / restore / fullscreen / exit_fullscreen. Each is its own window state.
    const action = String(args.action || '');
    const target = action === 'exit_fullscreen' ? (args.previous_state && args.previous_state !== 'fullscreen' ? args.previous_state : 'maximized') : WINDOW_STATES[action];
    if (!target) return { ok: false, code: 'bad_args', error: 'Unknown window action.' };
    const before = w.state;
    await chrome.windows.update(w.id, { state: target, ...(target !== 'minimized' ? { focused: true } : {}) });
    await new Promise((r) => setTimeout(r, 500));
    const after = await chrome.windows.get(w.id, { populate: true });
    return { ok: after.state === target, verified: after.state === target, previous_state: before, ...windowInfo(after),
      ...(after.state !== target ? { code: 'not_applied', error: 'The browser reported the window as "' + after.state + '" instead of "' + target + '".' } : {}) };
  }
  if (op === 'focus_tab') {
    const t = await chrome.tabs.update(Number(args.tab_id), { active: true }).catch(() => null);
    if (!t) return { ok: false, code: 'no_tab', error: 'That tab is not open any more.' };
    await chrome.windows.update(t.windowId, { focused: true }).catch(() => {});
    return { ok: true, ...tabInfo(t) };
  }
  const wantTab = args.tab_id || (/^form_/.test(op) && formTab ? currentId(formTab) : null);
  const t = (await activeTab(wantTab)) || (wantTab ? await activeTab(null) : null);
  if (!t) return { ok: false, code: 'no_tab', error: 'No browser window is open in this profile.' };
  if (/^form_/.test(op)) formTab = t.id;
  if (op === 'back' || op === 'forward' || op === 'refresh') {
    try {
      if (op === 'back') await chrome.tabs.goBack(t.id);
      else if (op === 'forward') await chrome.tabs.goForward(t.id);
      else await chrome.tabs.reload(t.id);
    } catch (e) {
      return { ok: false, code: 'no_history', error: op === 'refresh' ? 'It could not reload.' : 'There is no page to go ' + (op === 'back' ? 'back' : 'forward') + ' to.' };
    }
    return waitLoaded(t.id);
  }
  if (op === 'web_search') {
    const engine = SEARCH_URLS[args.engine] ? args.engine : 'google';
    const q = String(args.query || '').trim();
    if (!q) return { ok: false, code: 'bad_args', error: 'What should I search for?' };
    const start = engine === 'google' ? Math.max(0, Math.floor((Number(args.start) || 0) / 10) * 10) : 0;  // "show more": later pages
    const nav = await browse('navigate', { url: SEARCH_URLS[engine] + encodeURIComponent(q) + (start ? '&start=' + start : ''), tab_id: args.tab_id });
    if (!nav.ok) return nav;
    const [func, fargs] = EXTRACTORS[engine](max, args);
    const collect = async (tabId) => {
      let r = { ok: true, results: [] };
      for (let i = 0; i < 12; i++) {  // results often appear a moment after the page loads
        r = await run(tabId, func, fargs);
        if (!r.ok || (r.results || []).length) break;
        await new Promise((done) => setTimeout(done, 700));
      }
      return r;
    };
    // Google's "unusual traffic" page (google.com/sorry/…) is a CAPTCHA too
    const blocked = !!((nav.guard && nav.guard.captcha) || /^https:\/\/(www\.)?google\.[a-z.]+\/sorry\//.test(nav.url || ''));
    const res = blocked ? { ok: true, results: [] } : await collect(currentId(nav.tab_id));
    // Web search: one results page has about 10; for more (up to 20), read the next pages in the same tab, dropping repeats.
    let pages = 1;
    if (engine === 'google' && res.ok && !blocked) {
      const seen = new Set((res.results || []).map((x) => x.url));
      while ((res.results || []).length < max && pages < 3) {
        const more = await browse('navigate', { url: SEARCH_URLS.google + encodeURIComponent(q) + '&start=' + (start + pages * 10), tab_id: currentId(nav.tab_id) });
        pages++;
        if (!more.ok || (more.guard && more.guard.captcha)) break;
        const r2 = await collect(currentId(nav.tab_id));
        const fresh = (r2.results || []).filter((x) => !seen.has(x.url));
        if (!fresh.length) break;
        fresh.forEach((x) => seen.add(x.url));
        res.results = res.results.concat(fresh).slice(0, max);
      }
    }
    if (engine === 'google' && blocked && !start) {
      // Google wants a CAPTCHA (NeuroDesk never solves those): read DuckDuckGo's results instead, and say so.
      const alt = await browse('web_search', { engine: 'duckduckgo', query: q, max, tab_id: currentId(nav.tab_id) });
      if (alt.ok && (alt.results || []).length) return { ...alt, engine: 'google', source_engine: 'duckduckgo', fallback_reason: 'captcha' };
    }
    return { ...res, engine, source_engine: engine, query: q, pages, tab_id: currentId(nav.tab_id), title: nav.title,
      guard: blocked ? { ...(nav.guard || {}), captcha: true } : nav.guard };
  }
  if (op === 'extract') {
    const kind = EXTRACTORS[args.kind] ? args.kind : null;
    if (!kind) return { ok: false, code: 'bad_args', error: 'Unknown kind of results.' };
    const [func, fargs] = EXTRACTORS[kind](max, args);
    return withGuard(t.id, { ...(await run(t.id, func, fargs)), tab_id: t.id });
  }
  if (op === 'screenshot') {
    await chrome.tabs.update(t.id, { active: true }).catch(() => {});
    await new Promise((r) => setTimeout(r, 250));
    try {
      const data = await chrome.tabs.captureVisibleTab(t.windowId, { format: 'jpeg', quality: 70 });
      return { ok: true, ...tabInfo(t), image_base64: data.split(',')[1], mime: 'image/jpeg' };
    } catch (e) {
      return { ok: false, code: 'screenshot_failed', error: 'The browser did not allow a screenshot of this tab.' };
    }
  }
  // ---- forms (form_ops.js): read the form, fill it, attach files, move between pages; submit only when the agent
  // asks after the user's approval of the exact draft
  if (op === 'form_schema') {
    let r = { ok: true, fields: [] };
    for (let i = 0; i < 10; i++) {  // forms often render a moment after the page loads
      r = await run(t.id, form.formSchema, []);
      if (!r.ok || (r.fields || []).length || r.login_wall || r.closed) break;
      await new Promise((done) => setTimeout(done, 700));
    }
    return { ...r, tab_id: t.id };
  }
  if (op === 'form_fill') return { ...(await run(t.id, form.formFill, [args.values || {}])), tab_id: t.id };
  if (op === 'form_pick') return { ...(await run(t.id, form.formPick, [String(args.key || ''), String(args.value || '')])), tab_id: t.id };
  if (op === 'form_attach') {
    const files = (args.files || []).slice(0, 10);
    if (files.reduce((n, f) => n + String(f.b64 || '').length * 0.75, 0) > 15 * 1024 * 1024) return { ok: false, code: 'too_large', error: 'Files over 15 MB in total are not attached.' };
    return { ...(await run(t.id, form.formAttach, [String(args.key || ''), files])), tab_id: t.id };
  }
  if (op === 'form_nav') {
    const which = ['next', 'back', 'submit'].includes(args.which) ? args.which : null;
    if (!which) return { ok: false, code: 'bad_args', error: 'Unknown form button.' };
    const r = await run(t.id, form.formNav, [which]);
    if (!r.ok) return r;
    await new Promise((done) => setTimeout(done, 1500));
    const loaded = await waitLoaded(t.id, 30000);
    await new Promise((done) => setTimeout(done, 800));
    if (which === 'submit') return { ...(await run(currentId(t.id), form.formResult, [])), clicked: true, load: loaded.ok ? 'loaded' : loaded.code, tab_id: currentId(t.id) };
    return { ok: true, clicked: which, url: loaded.url, tab_id: currentId(t.id) };
  }
  if (op === 'form_result') return { ...(await run(t.id, form.formResult, [])), tab_id: t.id };
  const pageOps = {
    snapshot: [page.snapshot, [max * 10]],
    guard: [page.guard, []],
    click: [page.clickRef, [String(args.ref || '')]],
    type: [page.typeRef, [String(args.ref || ''), String(args.text || ''), !!args.submit]],
    select: [page.selectRef, [String(args.ref || ''), String(args.value || '')]],
    scroll: [page.scrollPage, [String(args.direction || 'down'), Number(args.amount) || 0]],
    press_key: [page.pressKey, [String(args.key || '')]],
    extract_text: [page.extractText, [Number(args.max_chars) || 15000]],
    extract_links: [page.extractLinks, [max * 10]],
    search_page: [page.searchPage, [String(args.query || '')]],
    hover: [page.hoverRef, [String(args.ref || '')]],
    click_text: [page.clickByText, [String(args.text || ''), String(args.tag || '')]],
    find_on_page: [page.findOnPage, [String(args.query || '')]],
    zoom: [page.zoomPage, [Number(args.level || 1.0)]],
  };
  if (op === 'media' || op === 'media_ops' || op === 'media_control' || op === 'media_status') {
    return { ...(await mediaOp(t.id, op === 'media_status' ? 'state' : String(args.action || 'state'), args.value ?? null)), tab_id: t.id };
  }
  if (pageOps[op]) {
    const [func, fargs] = pageOps[op];
    const res = await run(t.id, func, fargs);
    if (op === 'click' && res.ok) {  // a click may start a navigation: report where it ended up
      await new Promise((r) => setTimeout(r, 800));
      const after = await waitLoaded(t.id, 15000);
      return { ...res, url: after.url || res.url, title: after.title, navigated: (after.url || res.url) !== res.url_before };
    }
    return { ...res, tab_id: t.id };
  }
  return null;
}

async function handle(op, args) {
  const general = await browse(op, args || {});
  if (general) return general;
  if (op === 'list_gmail_tabs') return listGmailTabs();
  const { tab, error } = await tabFor(args.account_index, args.expected_email);
  if (error) return error;
  if (op === 'search') return inTab(tab.id, searchInPage, [String(args.query || ''), Number(args.max || 100)]);
  if (op === 'thread') return inTab(tab.id, threadInPage, [String(args.thread_id || '')]);
  if (op === 'reply') return inTab(tab.id, replyInPage, [String(args.thread_id || ''), String(args.body || '')]);
  return { ok: false, code: 'error', error: 'Unknown operation' };
}

chrome.runtime.onMessage.addListener((msg) => {
  if (msg && msg.type === 'reconnect') {
    if (ws) try { ws.close(); } catch (_) {}
    backoff = 2000;
    connect();
  }
  if (msg && msg.type === 'disconnect') {
    // the popup already removed the pairing code; drop the live connection so NeuroDesk stops seeing this profile
    if (ws) try { ws.close(); } catch (_) {}
    setStatus(false, 'Disconnected. Enter a pairing code to connect again.');
  }
});
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.alarms.create('keepalive', { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener(() => connect());
connect();

// For the extension's own browser tests (neurodesk_agent/tests/test_extension_chrome.py), run through DevTools in the
// service worker. Web pages cannot reach the service worker's scope, so this opens nothing to them.
globalThis.neurodeskHandle = handle;
