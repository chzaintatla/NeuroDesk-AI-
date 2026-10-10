// Functions run inside a Gmail tab (chrome.scripting.executeScript). Each one must be self-contained: Chrome
// copies only the function's own source into the page, so every helper is defined inside it.
//
// They use Gmail's web page the way a person would (its search box URL, thread view, Reply and Send buttons)
// and read what it shows. Gmail's page structure is not a published API and can change; when an expected
// element is missing they return a clear error instead of guessing.

export async function searchInPage(query, max) {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const visibleRows = () => [...document.querySelectorAll('div[role="main"] tr.zA')].filter((r) => r.offsetParent !== null);
  const signature = () => visibleRows().slice(0, 3).map((r) => r.innerText).join('|');
  const isEmpty = () => !!document.querySelector('div[role="main"] td.TC'); // "No messages matched your search"

  async function waitForChange(before, timeoutMs) {
    const end = Date.now() + timeoutMs;
    let last = null;
    let stableSince = 0;
    while (Date.now() < end) {
      await sleep(250);
      const sig = signature();
      if ((sig && sig !== before) || isEmpty()) {
        if (sig === last) { if (Date.now() - stableSince > 600) return true; } else { last = sig; stableSince = Date.now(); }
      }
    }
    return signature() !== before || isEmpty();
  }

  function parseRow(row) {
    const thread = row.querySelector('[data-legacy-thread-id]');
    const sender = row.querySelector('span[email]');
    const when = row.querySelector('td.xW span[title], td.xW [title]');
    const parsed = when ? new Date(when.getAttribute('title').replace(/ /g, ' ')) : null;
    return {
      thread_id: thread ? thread.getAttribute('data-legacy-thread-id') : null,
      from_name: sender ? (sender.getAttribute('name') || sender.innerText) : '',
      from_email: sender ? (sender.getAttribute('email') || '').toLowerCase() : '',
      subject: (row.querySelector('span.bog') || {}).innerText || '(no subject)',
      snippet: ((row.querySelector('span.y2') || {}).innerText || '').replace(/^\s*-\s*/, ''),
      received_at: parsed && !isNaN(parsed) ? parsed.toISOString() : null,
      received_label: when ? when.getAttribute('title') : '',
      unread: row.classList.contains('zE'),
    };
  }

  if (!document.querySelector('div[role="main"]')) {
    return { ok: false, code: 'not_loaded', error: 'Gmail has not finished loading in that tab, or it is signed out.' };
  }
  const before = signature();
  location.hash = '#search/' + encodeURIComponent(query);
  await waitForChange(before, 20000);

  const out = [];
  const seen = new Set();
  let complete = true;
  for (let page = 0; page < 20; page++) {
    for (const row of visibleRows()) {
      const m = parseRow(row);
      const key = m.thread_id || (m.subject + m.received_label);
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(m);
    }
    if (out.length >= max) { complete = false; break; }
    const older = document.querySelector('div[role="button"][aria-label="Older"], div[role="button"][data-tooltip="Older"]');
    if (!older || older.getAttribute('aria-disabled') === 'true') break;
    const sig = signature();
    older.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    older.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
    older.click();
    if (!(await waitForChange(sig, 15000))) { complete = false; break; }
  }
  // Gmail lists one row per conversation; the count below is conversations, not single messages
  return { ok: true, messages: out.slice(0, max), complete, unit: 'conversation' };
}

export async function threadInPage(threadId) {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  if (!/^[0-9a-f]{6,32}$/i.test(threadId)) return { ok: false, code: 'error', error: 'Not a Gmail thread id.' };
  location.hash = '#all/' + threadId;
  const end = Date.now() + 20000;
  while (Date.now() < end && !document.querySelector('div[role="main"] div.adn, div[role="main"] h2.hP')) await sleep(250);
  await sleep(500);
  const subject = (document.querySelector('div[role="main"] h2.hP') || {}).innerText || '';
  const messages = [...document.querySelectorAll('div[role="main"] div.adn')].map((el) => {
    const idEl = el.querySelector('[data-legacy-message-id]') || el.closest('[data-legacy-message-id]');
    const sender = el.querySelector('span.gD');
    const when = el.querySelector('span.g3[title]');
    const parsed = when ? new Date(when.getAttribute('title').replace(/ /g, ' ')) : null;
    const body = el.querySelector('div.a3s');
    return {
      message_id: idEl ? idEl.getAttribute('data-legacy-message-id') : null,
      from_name: sender ? (sender.getAttribute('name') || sender.innerText) : '',
      from_email: sender ? (sender.getAttribute('email') || '').toLowerCase() : '',
      received_at: parsed && !isNaN(parsed) ? parsed.toISOString() : null,
      body: body ? body.innerText.slice(0, 20000) : '',
    };
  });
  if (!messages.length) return { ok: false, code: 'not_found', error: 'That conversation could not be opened (it may have been deleted).' };
  return { ok: true, thread_id: threadId, subject, messages };
}

export async function replyInPage(threadId, bodyText) {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  async function waitFor(selector, ms) {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      const el = document.querySelector(selector);
      if (el) return el;
      await sleep(200);
    }
    return null;
  }
  const count = () => document.querySelectorAll('div[role="main"] div.adn').length;
  if (!/^[0-9a-f]{6,32}$/i.test(threadId)) return { ok: false, code: 'error', error: 'Not a Gmail thread id.' };
  if (!bodyText.trim()) return { ok: false, code: 'error', error: 'The reply is empty.' };

  location.hash = '#all/' + threadId;
  if (!(await waitFor('div[role="main"] div.adn', 20000))) return { ok: false, code: 'not_found', error: 'That conversation could not be opened.' };
  await sleep(600);
  const before = count();
  const replyButtons = [...document.querySelectorAll('div[role="main"] span.ams.bkH, div[role="main"] div[role="button"][aria-label="Reply"], div[role="main"] span[role="link"].ams.bkH')];
  const reply = replyButtons[replyButtons.length - 1];
  if (!reply) return { ok: false, code: 'ui_changed', error: 'Gmail\'s Reply button was not found. Nothing was sent.' };
  reply.click();
  const box = await waitFor('div[aria-label="Message Body"][contenteditable="true"], div[role="textbox"][contenteditable="true"]', 10000);
  if (!box) return { ok: false, code: 'ui_changed', error: 'Gmail\'s reply box did not open. Nothing was sent.' };
  box.focus();
  box.innerText = bodyText;
  box.dispatchEvent(new InputEvent('input', { bubbles: true }));
  await sleep(400);
  const send = document.querySelector('div[role="button"][aria-label^="Send"], div[role="button"][data-tooltip^="Send"]');
  if (!send) return { ok: false, code: 'ui_changed', error: 'Gmail\'s Send button was not found. The reply is left as a draft in Gmail; nothing was sent.' };
  send.click();

  // Verified only when the sent reply shows up in the conversation
  const end = Date.now() + 20000;
  while (Date.now() < end) {
    await sleep(500);
    if (count() > before) {
      const last = [...document.querySelectorAll('div[role="main"] div.adn')].pop();
      const idEl = last && (last.querySelector('[data-legacy-message-id]') || last.closest('[data-legacy-message-id]'));
      return { ok: true, verified: true, thread_id: threadId, message_id: idEl ? idEl.getAttribute('data-legacy-message-id') : null };
    }
  }
  const toast = document.querySelector('span.bAq, div[role="alert"]');
  const sentToast = toast && /sent/i.test(toast.innerText || '');
  return { ok: true, verified: false, thread_id: threadId, message_id: null,
           note: sentToast ? 'Gmail said "Message sent", but the reply did not appear in the conversation yet.' : 'Send was clicked, but Gmail did not confirm it.' };
}
