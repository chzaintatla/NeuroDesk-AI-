// Form automation: functions run inside the form's page (chrome.scripting.executeScript). Each one is
// self-contained (Chrome copies only the function's own source into the page).
//
// formSchema() reads the form the way assistive technology does: native inputs with their <label>s, and ARIA
// controls (radio groups, checkboxes, text boxes) such as Google Forms and Microsoft Forms use. Every field gets a
// stable key and is marked with data-nd-field so later steps find it again without coordinates or generated
// selectors. Nothing is submitted here; password, payment and one-time-code fields are reported and never filled.

export function formSchema() {
  const visible = (el) => {
    if (!el) return false;
    const r = el.getBoundingClientRect();
    const st = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && st.visibility !== 'hidden' && st.display !== 'none';
  };
  const clean = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const byIds = (ids) => clean((ids || '').split(/\s+/).map((id) => document.getElementById(id)).filter(Boolean).map((e) => e.innerText).join(' '));
  const sensitive = (el) => {
    const t = (el.getAttribute('type') || '').toLowerCase();
    const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
    return t === 'password' || ac.startsWith('cc-') || ac === 'one-time-code' || /card.?number|cvv|cvc|iban|otp|security.?code/i.test((el.name || '') + ' ' + (el.id || ''));
  };
  // the question block a control belongs to (Google / Microsoft Forms put each question in a list item)
  const block = (el) => el.closest('[role="listitem"], fieldset, .form-group, .field, .question, li') || el.parentElement;
  const headingOf = (b) => {
    if (!b) return '';
    const h = b.querySelector('[role="heading"], legend, label, h1, h2, h3, h4, .question-title, [data-automation-id="questionTitle"]');
    return clean(h ? h.innerText : '');
  };
  const labelOf = (el) => clean(
    el.getAttribute('aria-label') || (el.labels && el.labels[0] && el.labels[0].innerText) || byIds(el.getAttribute('aria-labelledby')) ||
    el.getAttribute('title') || headingOf(block(el)) || el.getAttribute('placeholder') || el.name || el.id);
  const describe = (el) => clean(byIds(el.getAttribute('aria-describedby')));
  const requiredOf = (el, label, b) => !!(el.required || el.getAttribute('aria-required') === 'true' || /\*\s*$/.test(label) ||
    (b && b.querySelector('[aria-label="Required question"], .required, [aria-required="true"]')));
  const errorOf = (el, b) => {
    if (el.validationMessage && el.matches && el.matches(':invalid') && el.dataset.ndTouched) return clean(el.validationMessage);
    const e = b && b.querySelector('[role="alert"], [aria-live="assertive"], .error, .invalid-feedback, [id*="error" i]');
    return e && visible(e) ? clean(e.innerText).slice(0, 200) : '';
  };
  const slug = (s) => clean(s).toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '').slice(0, 50) || 'field';
  const sectionOf = (el) => {
    const fs = el.closest('fieldset');
    if (fs && fs.querySelector('legend')) return clean(fs.querySelector('legend').innerText);
    return '';
  };

  const fields = [];
  const used = new Set();
  const keyFor = (base) => {
    let k = slug(base), i = 2;
    while (used.has(k)) k = slug(base) + '_' + (i++);
    used.add(k);
    return k;
  };
  document.querySelectorAll('[data-nd-field]').forEach((e) => e.removeAttribute('data-nd-field'));
  const seenGroups = new Set();
  const skip = new Set();
  // a date asked as three boxes (Month / Day / Year, e.g. Google Forms) is one field with a YYYY-MM-DD value
  const dateBlocks = new Map();
  for (const el of document.querySelectorAll('input')) {
    const part = (el.getAttribute('aria-label') || (el.labels && el.labels[0] && el.labels[0].innerText) || '').trim().toLowerCase();
    if (!/^(month|day|year)$/.test(part) || !visible(el)) continue;
    const b = block(el);
    if (!dateBlocks.has(b)) dateBlocks.set(b, {});
    dateBlocks.get(b)[part] = el;
  }
  for (const [b, parts] of dateBlocks) {
    if (!(parts.month && parts.day && parts.year)) continue;
    const label = headingOf(b) || 'Date';
    const key = keyFor(label);
    const v = [parts.year.value, parts.month.value, parts.day.value];
    [parts.month, parts.day, parts.year].forEach((e) => { e.setAttribute('data-nd-field', key); skip.add(e); });
    fields.push({ key, label, type: 'date', required: requiredOf(parts.month, label, b), value: v.every(Boolean) ? v[0].padStart(4, '0') + '-' + v[1].padStart(2, '0') + '-' + v[2].padStart(2, '0') : '',
      section: '', description: '', error: errorOf(parts.month, b), control: 'split_date' });
  }

  // native controls
  for (const el of document.querySelectorAll('input, textarea, select')) {
    if (skip.has(el)) continue;
    const type = (el.tagName === 'INPUT' ? (el.getAttribute('type') || 'text') : el.tagName.toLowerCase()).toLowerCase();
    if (['hidden', 'submit', 'button', 'reset', 'image', 'search'].includes(type)) continue;
    if (type !== 'file' && !visible(el)) continue;
    if (type === 'file' && !visible(el) && !visible(el.parentElement)) continue;
    const b = block(el);
    if (type === 'radio' || type === 'checkbox') {
      const groupName = el.name || '';
      const gkey = type + ':' + (groupName || labelOf(el));
      if (type === 'radio' || groupName) {
        if (seenGroups.has(gkey)) continue;
        seenGroups.add(gkey);
        const members = groupName ? [...document.querySelectorAll('input[type="' + type + '"][name="' + CSS.escape(groupName) + '"]')].filter(visible) : [el];
        const fs = el.closest('fieldset');
        const label = clean((fs && fs.querySelector('legend') && fs.querySelector('legend').innerText) || headingOf(b) || groupName);
        const key = keyFor(groupName || label);
        members.forEach((m) => m.setAttribute('data-nd-field', key));
        const options = members.map((m) => clean((m.labels && m.labels[0] && m.labels[0].innerText) || m.getAttribute('aria-label') || m.value));
        const checked = members.filter((m) => m.checked).map((m) => clean((m.labels && m.labels[0] && m.labels[0].innerText) || m.value));
        fields.push({ key, label, type: type === 'radio' ? 'radio' : 'checkbox_group', required: members.some((m) => m.required) || requiredOf(el, label, b),
          options, value: type === 'radio' ? (checked[0] || '') : checked, section: sectionOf(el), description: describe(el),
          error: errorOf(el, b), disabled: members.every((m) => m.disabled), control: 'native' });
        continue;
      }
    }
    const label = labelOf(el);
    const key = keyFor(el.name || el.id || label);
    el.setAttribute('data-nd-field', key);
    const f = { key, label, type: type === 'select-one' ? 'select' : type, required: requiredOf(el, label, b), section: sectionOf(el),
      description: describe(el), placeholder: el.getAttribute('placeholder') || '', error: errorOf(el, b), disabled: !!el.disabled,
      control: 'native', sensitive: sensitive(el) };
    if (el.tagName === 'SELECT') {
      f.type = el.multiple ? 'multiselect' : 'select';
      f.options = [...el.options].filter((o) => o.value !== '' || o.text.trim()).map((o) => clean(o.text)).filter((t) => t && !/^(select|choose|--)/i.test(t));
      f.value = el.multiple ? [...el.selectedOptions].map((o) => clean(o.text)) : clean(el.selectedOptions[0] ? el.selectedOptions[0].text : '');
    } else if (type === 'checkbox') {
      f.type = 'checkbox';
      f.value = !!el.checked;
    } else if (type === 'file') {
      f.accept = el.getAttribute('accept') || '';
      f.multiple = !!el.multiple;
      f.value = [...(el.files || [])].map((x) => x.name);
    } else {
      f.value = f.sensitive ? '' : String(el.value || '');
      if (el.maxLength > 0) f.max_length = el.maxLength;
      if (el.getAttribute('pattern')) f.pattern = el.getAttribute('pattern');
      if (el.min) f.min = el.min;
      if (el.max) f.max = el.max;
    }
    fields.push(f);
  }

  // ARIA radio groups / checkboxes / list boxes (Google Forms, Microsoft Forms and other custom controls)
  for (const g of document.querySelectorAll('[role="radiogroup"]')) {
    if (!visible(g) || g.querySelector('input[type="radio"]')) continue;
    const b = block(g);
    const label = clean(byIds(g.getAttribute('aria-labelledby')) || g.getAttribute('aria-label') || headingOf(b));
    const key = keyFor(label);
    g.setAttribute('data-nd-field', key);
    const radios = [...g.querySelectorAll('[role="radio"]')];
    fields.push({ key, label, type: 'radio', required: requiredOf(g, label, b), options: radios.map((r) => clean(r.getAttribute('aria-label') || r.getAttribute('data-value') || r.innerText)),
      value: clean((radios.find((r) => r.getAttribute('aria-checked') === 'true') || {}).getAttribute?.('aria-label') || ''), section: '', error: errorOf(g, b), control: 'aria' });
  }
  const ariaChecks = [...document.querySelectorAll('[role="checkbox"]')].filter((c) => visible(c) && !c.closest('[data-nd-field]'));
  const byBlock = new Map();
  for (const c of ariaChecks) {
    const b = block(c.closest('[role="list"]') || c);
    if (!byBlock.has(b)) byBlock.set(b, []);
    byBlock.get(b).push(c);
  }
  for (const [b, boxes] of byBlock) {
    const label = headingOf(b) || clean(boxes[0].getAttribute('aria-label'));
    const key = keyFor(label);
    boxes.forEach((c) => c.setAttribute('data-nd-field', key));
    fields.push({ key, label, type: 'checkbox_group', required: requiredOf(boxes[0], label, b),
      options: boxes.map((c) => clean(c.getAttribute('aria-label') || c.getAttribute('data-answer-value') || c.innerText)),
      value: boxes.filter((c) => c.getAttribute('aria-checked') === 'true').map((c) => clean(c.getAttribute('aria-label') || c.innerText)), section: '', error: errorOf(boxes[0], b), control: 'aria' });
  }
  const placeholder = /^(choose|select|--|pick)/i;
  const optionsOf = (el) => {
    const ctl = el.getAttribute('aria-controls');
    const host = (ctl && document.getElementById(ctl)) || el;
    return [...host.querySelectorAll('[role="option"]')];
  };
  const chosenOf = (el, opts) => {
    const sel = opts.find((o) => o.getAttribute('aria-selected') === 'true' && !placeholder.test(clean(o.getAttribute('data-value') || o.innerText)));
    if (sel) return clean(sel.getAttribute('data-value') || sel.innerText);
    const shown = clean(el.innerText);
    return shown && !placeholder.test(shown) && opts.some((o) => clean(o.getAttribute('data-value') || o.innerText) === shown) ? shown : '';
  };
  const customLists = [...document.querySelectorAll('[role="listbox"], [role="combobox"][aria-haspopup="listbox"], div[role="combobox"]')]
    .filter((e) => visible(e) && !e.closest('[data-nd-field]') && e.tagName !== 'INPUT' && e.tagName !== 'SELECT');
  for (const lb of customLists) {
    const b = block(lb);
    const label = clean(lb.getAttribute('aria-label') || byIds(lb.getAttribute('aria-labelledby')) || headingOf(b));
    const key = keyFor(label);
    lb.setAttribute('data-nd-field', key);
    const opts = optionsOf(lb);
    const names = opts.map((o) => clean(o.getAttribute('data-value') || o.innerText)).filter((t) => t && !placeholder.test(t));
    fields.push({ key, label, type: 'listbox', required: requiredOf(lb, label, b), options: names, value: chosenOf(lb, opts), section: '', control: 'aria_list',
      error: errorOf(lb, b), ...(names.length ? {} : { unsupported: 'custom drop-down list whose choices could not be read' }) });
  }

  // buttons that move between pages / submit (found by their visible words, never clicked here)
  const buttons = [...document.querySelectorAll('button, input[type="submit"], [role="button"]')].filter(visible);
  const word = (b) => clean(b.innerText || b.value || b.getAttribute('aria-label')).toLowerCase();
  const submit = buttons.find((b) => /^(submit|send|apply|register|sign up|finish|complete|done)\b/.test(word(b)) || b.type === 'submit' && !/next|continue/.test(word(b)));
  const next = buttons.find((b) => /^(next|continue)\b/.test(word(b)));
  const back = buttons.find((b) => /^(back|previous)\b/.test(word(b)));
  document.querySelectorAll('[data-nd-nav]').forEach((e) => e.removeAttribute('data-nd-nav'));
  if (submit) submit.setAttribute('data-nd-nav', 'submit');
  if (next) next.setAttribute('data-nd-nav', 'next');
  if (back) back.setAttribute('data-nd-nav', 'back');

  const text = (document.body && document.body.innerText || '').slice(0, 20000).toLowerCase();
  const formTitle = clean((document.querySelector('[role="heading"][aria-level="1"], h1') || {}).innerText || document.title);
  return {
    ok: true, url: location.href, title: formTitle, page_title: document.title, domain: location.hostname, fields,
    has_submit: !!submit, submit_label: submit ? word(submit) : null, has_next: !!next, has_back: !!back,
    captcha: !!document.querySelector('iframe[src*="recaptcha"], iframe[src*="hcaptcha"], .g-recaptcha, [data-sitekey]'),
    login: [...document.querySelectorAll('input[type="password"]')].some(visible) && !fields.some((f) => f.type !== 'password'),
    login_wall: /sign in to continue|you need permission|to fill out this form, you must be signed in|sign in to google to save your progress/.test(text) && fields.length === 0,
    closed: /no longer accepting responses|form is closed|this form has been closed/.test(text),
  };
}

// Fills the given fields ({key: value}); returns what each field shows afterwards. Never submits.
export function formFill(values) {
  const clean = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const norm = (s) => clean(s).toLowerCase();
  const fire = (el, ...types) => types.forEach((t) => el.dispatchEvent(new Event(t, { bubbles: true })));
  const setNative = (el, v) => {
    const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : el.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    const d = Object.getOwnPropertyDescriptor(proto, 'value');
    if (d && d.set) d.set.call(el, v); else el.value = v;
  };
  const rawLabel = (o) => clean((o.labels && o.labels[0] && o.labels[0].innerText) || o.getAttribute('aria-label') || o.getAttribute('data-value') || o.getAttribute('data-answer-value') || o.value || o.innerText);
  const optLabel = (o) => norm((o.labels && o.labels[0] && o.labels[0].innerText) || o.getAttribute('aria-label') || o.getAttribute('data-value') || o.getAttribute('data-answer-value') || o.value || o.innerText);
  const results = {};
  for (const [key, value] of Object.entries(values || {})) {
    const els = [...document.querySelectorAll('[data-nd-field="' + CSS.escape(key) + '"]')];
    if (!els.length) { results[key] = { ok: false, code: 'stale', error: 'The field is no longer on the page.' }; continue; }
    const el = els[0];
    try {
      el.scrollIntoView({ block: 'center' });
      if (el.disabled || el.getAttribute('aria-disabled') === 'true') { results[key] = { ok: false, code: 'disabled', error: 'The field is disabled.' }; continue; }
      const t = (el.getAttribute('type') || '').toLowerCase();
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
      if (t === 'password' || ac.startsWith('cc-') || ac === 'one-time-code') { results[key] = { ok: false, code: 'sensitive_field', error: 'NeuroDesk does not fill passwords, payment details or codes.' }; continue; }
      if (t === 'file') { results[key] = { ok: false, code: 'file_field', error: 'Files are attached separately.' }; continue; }
      if (els.length === 3 && els.every((e) => /^(month|day|year)$/i.test((e.getAttribute('aria-label') || '').trim()))) {
        const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value));
        if (!m) { results[key] = { ok: false, code: 'bad_date', error: 'Use YYYY-MM-DD.' }; continue; }
        const part = { year: m[1], month: String(Number(m[2])), day: String(Number(m[3])) };
        for (const e of els) { const k = (e.getAttribute('aria-label') || '').trim().toLowerCase(); e.focus(); setNative(e, part[k]); fire(e, 'input', 'change'); e.dispatchEvent(new Event('blur', { bubbles: true })); }
        const got = els.map((e) => ({ k: (e.getAttribute('aria-label') || '').trim().toLowerCase(), v: e.value })).reduce((o, x) => ({ ...o, [x.k]: x.v }), {});
        const shown = String(got.year).padStart(4, '0') + '-' + String(got.month).padStart(2, '0') + '-' + String(got.day).padStart(2, '0');
        results[key] = { ok: shown === String(value), value: shown };
        continue;
      }
      if (el.getAttribute('role') === 'radiogroup' || t === 'radio') {
        const opts = el.getAttribute('role') === 'radiogroup' ? [...el.querySelectorAll('[role="radio"]')] : els;
        const pick = opts.find((o) => optLabel(o) === norm(value)) || opts.find((o) => optLabel(o).startsWith(norm(value)));
        if (!pick) { results[key] = { ok: false, code: 'no_option', error: 'No such choice.' }; continue; }
        pick.click();
        const now = opts.find((o) => o.checked || o.getAttribute('aria-checked') === 'true');
        results[key] = { ok: !!now && now === pick, value: now ? rawLabel(now) : '' };
        continue;
      }
      if (el.getAttribute('role') === 'checkbox' || (t === 'checkbox' && els.length > 1) || (t === 'checkbox' && Array.isArray(value))) {
        const want = new Set((Array.isArray(value) ? value : [value]).map(norm));
        for (const o of els) {
          const on = o.checked || o.getAttribute('aria-checked') === 'true';
          if (want.has(optLabel(o)) !== on) o.click();
        }
        const now = els.filter((o) => o.checked || o.getAttribute('aria-checked') === 'true').map((o) => rawLabel(o));
        results[key] = { ok: now.length === want.size, value: now };
        continue;
      }
      if (t === 'checkbox') {
        const want = value === true || /^(yes|true|checked|on|agree|1)$/i.test(String(value));
        if (el.checked !== want) el.click();
        results[key] = { ok: el.checked === want, value: el.checked };
        continue;
      }
      if (el.tagName === 'SELECT') {
        const opt = [...el.options].find((o) => norm(o.text) === norm(value) || norm(o.value) === norm(value)) || [...el.options].find((o) => norm(o.text).startsWith(norm(value)));
        if (!opt) { results[key] = { ok: false, code: 'no_option', error: 'No such choice.' }; continue; }
        setNative(el, opt.value);
        fire(el, 'input', 'change');
        results[key] = { ok: el.value === opt.value, value: clean(el.selectedOptions[0] ? el.selectedOptions[0].text : '') };
        continue;
      }
      if (el.getAttribute('role') === 'listbox' || el.getAttribute('role') === 'combobox') { results[key] = { ok: false, code: 'use_pick', error: 'A custom drop-down list is chosen with formPick.' }; continue; }
      el.focus();
      if (el.isContentEditable) el.innerText = String(value); else setNative(el, String(value));
      el.dataset.ndTouched = '1';
      fire(el, 'input', 'change');
      el.dispatchEvent(new Event('blur', { bubbles: true }));
      const shown = el.isContentEditable ? el.innerText : el.value;
      results[key] = { ok: String(shown) === String(value), value: shown, ...(String(shown) !== String(value) ? { code: 'changed_by_page', error: 'The page changed the value to "' + String(shown).slice(0, 80) + '".' } : {}) };
    } catch (e) {
      results[key] = { ok: false, code: 'error', error: String(e && e.message || e).slice(0, 160) };
    }
  }
  return { ok: true, results, url: location.href };
}

// Attaches files to a file input: [{name, mime, b64}]. Returns the names the input now holds.
export function formAttach(key, files) {
  const el = document.querySelector('[data-nd-field="' + CSS.escape(String(key)) + '"]');
  if (!el || (el.getAttribute('type') || '').toLowerCase() !== 'file') return { ok: false, code: 'stale', error: 'The upload field is no longer on the page.' };
  if (!el.multiple && files.length > 1) return { ok: false, code: 'too_many', error: 'This field takes one file.' };
  const dt = new DataTransfer();
  for (const f of files) {
    const bin = atob(f.b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    dt.items.add(new File([bytes], f.name, { type: f.mime || 'application/octet-stream' }));
  }
  el.files = dt.files;
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
  const now = [...(el.files || [])].map((x) => ({ name: x.name, size: x.size }));
  return { ok: now.length === files.length && now.every((x, i) => x.name === files[i].name), files: now };
}

// Clicks the page's own Next / Back / Submit button found by formSchema (data-nd-nav). Submit is only called by
// the agent after the user approved the exact draft.
export function formNav(which) {
  const el = document.querySelector('[data-nd-nav="' + CSS.escape(String(which)) + '"]');
  if (!el) return { ok: false, code: 'no_button', error: 'The ' + which + ' button is not on the page.' };
  if (el.disabled || el.getAttribute('aria-disabled') === 'true') return { ok: false, code: 'disabled', error: 'The ' + which + ' button is disabled.' };
  const before = location.href;
  el.scrollIntoView({ block: 'center' });
  el.click();
  return { ok: true, clicked: which, url_before: before };
}

// After submitting: what the page shows (confirmation, validation errors, sign-in, CAPTCHA, or nothing clear).
export function formResult() {
  const text = (document.body && document.body.innerText || '').replace(/\s+/g, ' ').slice(0, 20000);
  const low = text.toLowerCase();
  const errors = [...document.querySelectorAll('[role="alert"], [aria-invalid="true"], .error, .invalid-feedback')]
    .map((e) => (e.innerText || e.getAttribute('aria-label') || '').trim()).filter((t) => t && t.length < 300).slice(0, 10);
  const confirmed = /your response has been recorded|thanks for (your )?(submitting|applying|registering|your response)|thank you for (your )?(submission|application|registering|response|applying)|successfully (submitted|sent|registered)|we('|’)ve received your|submission (was )?(received|successful)|application (was )?(received|submitted)/i.test(low);
  const ref = (text.match(/(?:confirmation|reference|application|receipt|ticket|submission)\s*(?:number|no\.?|id|#|code)?\s*[:#]?\s*([A-Z0-9][A-Z0-9-]{4,30})/i) || [])[1] || null;
  const captcha = !!document.querySelector('iframe[src*="recaptcha"], iframe[src*="hcaptcha"], .g-recaptcha') || /verify you are (a )?human|are you a robot/.test(low);
  const login = [...document.querySelectorAll('input[type="password"]')].some((e) => e.getBoundingClientRect().width > 0) || /sign in to continue|please sign in/.test(low);
  return { ok: true, url: location.href, title: document.title, confirmed, reference: confirmed ? ref : null, errors, captcha, login,
    still_has_submit: !!document.querySelector('[data-nd-nav="submit"]'), excerpt: text.slice(0, 600) };
}

// Chooses an option in a custom drop-down list (a click opens it, then the matching option is clicked). Async: the
// page needs a moment to draw the options. Returns what the list shows afterwards.
export async function formPick(key, value) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const clean = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const norm = (s) => clean(s).toLowerCase();
  const el = document.querySelector('[data-nd-field="' + CSS.escape(String(key)) + '"]');
  if (!el) return { ok: false, code: 'stale', error: 'The list is no longer on the page.' };
  const host = () => { const c = el.getAttribute('aria-controls'); return (c && document.getElementById(c)) || el; };
  const label = (o) => clean(o.getAttribute('data-value') || o.innerText);
  el.scrollIntoView({ block: 'center' });
  let opts = [...host().querySelectorAll('[role="option"]')];
  if (!opts.some((o) => o.getBoundingClientRect().height > 0)) { el.click(); await wait(350); opts = [...host().querySelectorAll('[role="option"]')]; }
  if (!opts.length) opts = [...document.querySelectorAll('[role="option"]')];
  const want = norm(value);
  const pick = opts.find((o) => norm(label(o)) === want) || opts.find((o) => norm(label(o)).startsWith(want));
  if (!pick) return { ok: false, code: 'no_option', error: 'No such choice. Choices: ' + opts.map(label).filter(Boolean).slice(0, 20).join(', ') };
  pick.click();
  await wait(350);
  const now = [...host().querySelectorAll('[role="option"]')].find((o) => o.getAttribute('aria-selected') === 'true');
  const shown = now ? label(now) : '';
  return { ok: norm(shown) === norm(label(pick)), value: shown };
}
