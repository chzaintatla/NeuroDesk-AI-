const $ = (id) => document.getElementById(id);
let stored = {};

async function load() {
  stored = await chrome.storage.local.get(['pair_code', 'profile_label', 'status']);
  $('code').value = stored.pair_code || '';
  $('label').value = stored.profile_label || '';
  show(stored.status);
}

function browserName() {
  const brands = (navigator.userAgentData && navigator.userAgentData.brands) || [];
  if (brands.some((b) => /Edge/i.test(b.brand))) return 'Edge';
  if (brands.some((b) => /Chrome/i.test(b.brand))) return 'Chrome';
  return 'Browser';
}

// Connected: a confirmation page that does not show the pairing code. Otherwise: the setup form.
function show(status) {
  const connected = !!(status && status.connected);
  $('done').hidden = !connected;
  $('setup').hidden = connected;
  if (connected) {
    $('chipname').textContent = (stored.profile_label || '').trim() || browserName() + ' profile';
    return;
  }
  const el = $('status');
  el.innerHTML = '';
  const line = document.createElement('div');
  line.className = status ? 'bad' : '';
  line.textContent = status ? (status.error || 'Not connected.') : 'Not connected yet.';
  el.appendChild(line);
}

$('save').addEventListener('click', async () => {
  stored.pair_code = $('code').value.trim().toUpperCase();
  stored.profile_label = $('label').value.trim();
  await chrome.storage.local.set({ pair_code: stored.pair_code, profile_label: stored.profile_label });
  chrome.runtime.sendMessage({ type: 'reconnect' });
  $('status').textContent = 'Connecting…';
});

$('disconnect').addEventListener('click', async () => {
  stored.pair_code = '';
  await chrome.storage.local.remove('pair_code');
  chrome.runtime.sendMessage({ type: 'disconnect' });
  $('code').value = '';
  show({ connected: false, error: 'Disconnected. Enter a pairing code to connect again.' });
});

chrome.storage.onChanged.addListener((changes) => {
  if (changes.profile_label) stored.profile_label = changes.profile_label.newValue;
  if (changes.status) show(changes.status.newValue);
});
load();
