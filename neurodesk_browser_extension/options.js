const $ = (id) => document.getElementById(id);

async function load() {
  const s = await chrome.storage.local.get(['pair_code', 'profile_label', 'status']);
  $('code').value = s.pair_code || '';
  $('label').value = s.profile_label || '';
  show(s.status);
}

function show(status) {
  const el = $('status');
  if (!status) { el.textContent = 'Not connected yet.'; return; }
  el.innerHTML = '';
  const line = document.createElement('div');
  line.className = status.connected ? 'ok' : 'bad';
  line.textContent = status.connected ? 'Connected to NeuroDesk on this PC.' : (status.error || 'Not connected.');
  el.appendChild(line);
}

$('save').addEventListener('click', async () => {
  await chrome.storage.local.set({ pair_code: $('code').value.trim().toUpperCase(), profile_label: $('label').value.trim() });
  chrome.runtime.sendMessage({ type: 'reconnect' });
  $('status').textContent = 'Connecting…';
});

chrome.storage.onChanged.addListener((changes) => { if (changes.status) show(changes.status.newValue); });
load();
