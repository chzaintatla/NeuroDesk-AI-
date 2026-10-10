// NeuroDesk Browser Email — background service worker.
//
// Keeps one WebSocket to the NeuroDesk agent on this PC (ws://127.0.0.1:8002/ext) and answers its requests by
// working in this profile's open Gmail tabs, the same way the user would: Gmail's own search, its own thread
// view, its own Reply and Send buttons. It reads only what Gmail shows on the page. It has no "cookies"
// permission and never reads cookies, local storage or tokens.

import { searchInPage, threadInPage, replyInPage } from './gmail_page.js';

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
    ws.send(JSON.stringify({
      type: 'hello', pair_code: s.pair_code, install_id: s.install_id, browser: browserName(),
      profile_label: s.profile_label || '',
    }));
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
        result = { ok: false, code: 'error', error: String(e && e.message || e) };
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

async function inTab(tabId, func, args) {
  const [res] = await chrome.scripting.executeScript({ target: { tabId }, world: 'ISOLATED', func, args });
  return res && res.result ? res.result : { ok: false, code: 'error', error: 'Gmail did not respond.' };
}

async function handle(op, args) {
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
});
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.alarms.create('keepalive', { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener(() => connect());
connect();
