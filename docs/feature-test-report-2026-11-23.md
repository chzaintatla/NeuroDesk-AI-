# Feature review and test report — 2026-11-23

What was asked for, what was changed, and what was actually tested (and how). "Tested live" means it was run on this PC; "tested with the PC simulated"
means the backend test suite played the PC's answers; "not tested" means exactly that.

## 1. Where to open it: browser, then profile — for every web tool

| Item | Change | Status |
|---|---|---|
| Tools → YouTube, Gmail, GitHub, Maps, Open a website, Search the web, Outlook (web) | These tiles used to run `Start-Process <url>` (default browser, no question). `POST /actions/run` now sends them through the same path as the request typed in the chat (`plan_and_dispatch`): it asks **which browser**, then **which profile**, then opens it there. | Tested with the PC simulated (`tests/test_mail_draft.py::test_tools_web_tiles_ask_for_the_browser_first`, 7 cases) |
| YouTube tile with no search phrase | The phrase is now optional: empty opens YouTube itself. | Tested with the PC simulated |
| After choosing, the user stays in the chat | For `web_*` / `mail_*` actions the app no longer arms "go back to the Tools screen" (`run_in_chat.dart`), because the user carries on in the chat (play, pause, compose). | Mobile tests pass; not tried on a phone |
| Fill a web form | Unchanged: it already returns to the form screen after the browser/profile are chosen (`chat_return.dart`). | Existing test `form_fill_screen_test.dart` passes |
| Profile without the NeuroDesk extension | (New code path) A request that carries a pending page (`then_text`) opens that page in the profile and says the extension is needed to click/play inside it. | Tested with the PC simulated |

## 2. Email: draft → approval → send

`app/services/mail_draft.py` (new). An email is never sent straight from a request any more — not from the AI planner (`email.send` / `email.compose`),
not from Tools ("Send an email", "Compose in Gmail"):

1. The chat shows the draft (To, Subject, Send with, text) with buttons **Approve and send** / **Cancel**.
2. Typing a change ("make it shorter", "add that I'll be late") rewrites the draft with the AI and asks again (version 2, 3 …).
3. Only an approval sends it. A second "yes" finds no open draft, so nothing is sent twice. An unrelated message leaves the draft open.
4. Gmail: asks browser and profile, opens Gmail's compose page filled in, shows the draft; after approval finds Gmail's own **Send** button, presses it
   and checks that the compose page closed. NeuroDesk mail: sent by the server. Outlook: sent through Outlook on the PC.

Tested with the PC simulated: approve-then-send, cancel, rewrite then send the *new* text, unrelated message ignored, and the whole Gmail path
(discover → browser → profile → connect → compose page → draft → approve → snapshot → click Send → "Sent"). **Not tested against a real Gmail page** — the
Send button is found by its accessible name ("Send …"), which Gmail can change.

## 3. Apps: open on top, result shown, no shrinking

| Item | Finding | Change | Status |
|---|---|---|---|
| App opens behind other windows | Windows only flashes the taskbar for a window that is not allowed to take the focus. | `bring_to_front()` in the agent (Alt tap + thread attach + topmost toggle), used after every launch, for "already open", for "focus", and for the generic `open_app`. | **Tested live**: Calculator launched fresh in 3.1 s and was the foreground window |
| Calculator "not found" after launch | **Real bug found by the live test.** Store apps (Calculator, Settings…) run inside Windows' frame host, so their window was never matched to the app: launch said "not verified", never brought it forward, never noticed "already open", and typed keys went elsewhere (result `0`). | `_windows_of()` now matches a Store app's window by title. | **Tested live**: already-open detected, brought to front, `5+20` → `25`, fresh launch `12*12` → `144` |
| Task result not shown | The UI loop only listed text boxes; Calculator's answer is a read-only text ("Display is 25"). | `ui_tree` returns `readouts`; the model sees them; the final message starts with **## ✅ Result: 25**, above "Done in …". The typed-sum path (`app_keys`) shows it too. | Readout **tested live** (`['Expression is 5 + 20=', 'Display is 25']`); chat wording tested with the PC simulated |
| Browser window shrinks to half after a web task | Cause not reproduced here. Likeliest: a browser window opened for a profile uses the small size that profile last had. | Chromium launches use `--start-maximized`, the new window is maximized and raised, extension `windows.create` uses `state: maximized`. Windows that were already open are never resized. | **Not tested** (needs a real profile launch) |

## 4. Windows settings and brightness

| Item | Finding | Change | Status |
|---|---|---|---|
| Brightness did nothing | **Real bug.** `Get-CimInstance` returns objects without callable methods, so `$m.WmiSetBrightness(...)` always threw and the catch printed "this screen can't change". | `Invoke-CimMethod`, then the new value is read back ("Brightness is now 60%"). A failure now fails the task with the reason. | **Tested live**: 100 → 60 → 100, read back each time (restored) |
| Wi-Fi etc. only opened the Settings page | Nothing came back to the phone. | Each page opens Settings **and** reports its data (`app/api/settings_scripts.py`): Wi-Fi (connected network, signal, speed, available and saved networks), Network, Bluetooth (adapter, paired devices), Display (resolution, refresh rate, scale, brightness, mode), Sound (volume, mute, devices), Power (plan, battery, screen timeout), Notifications, Storage (per drive), Windows Update. Shown as formatted text. | **Tested live** except Update's last fix, which was re-checked only by the unit tests |
| Multi-line scripts | A script with here-strings / C# can't be one command-line argument. | The agent sends multi-line PowerShell encoded (`-EncodedCommand`) and reads UTF-8. | **Tested live** through the agent's own executor |
| Dark mode on/off | Already worked (you confirmed). | none | — |
| Volume | The volume-set script was left as is; reading the current volume is new (Sound page). | — | Volume **read** tested live (60%, not muted); **setting** not retested |

## 5. File management (zip and the rest)

Run for real against a temporary folder in Documents (since removed): create folder, **zip** (237 bytes, 2 files), **verify zip**, **extract**, copy, rename, move,
search, details, delete (goes to the Recycle Bin), and a **zip-slip archive is refused** ("unsafe path (../evil.txt)"). All passed. Also the agent's
`test_file_manager.py` and the backend's `test_file_manager_chat.py`. Two behaviours worth knowing: a destination folder must exist first, and zipping
an existing name makes `name (1).zip` instead of overwriting.

## 6. Remote view layout

Sideways (landscape / fullscreen) the top status bar and the bottom toolbar are each split in two and stand down the left and right edges
(`RemoteDesktopScreen._rail`): left = PC name/state, signal, latency + half the buttons; right = quality, reconnect, disconnect + the other half. The PC's
picture gets the whole height, and so is as large as the phone's width allows. Portrait is unchanged. `flutter analyze` is clean and the existing remote
desktop tests pass. **Not looked at on a phone** — please check the rail widths on your device.

## 7. Test runs

* Backend, whole suite: 937 passed (the one failure in that run was the old brightness test, updated afterwards; the new tests pass).
* New backend tests: `tests/test_mail_draft.py` (13), `tests/test_settings_control.py` (+11).
* Mobile: `remote_desktop_test`, `run_in_chat_test`, `chat_return_test` pass; `flutter analyze` clean on the changed files.
* Agent: see the final summary for the last run (it needs `pywinauto`/`PIL`, which the project's own Python here does not have; a scratch virtual
  environment outside the project was used for the live tests).

## 8. Not done / needs your eyes

* Gmail Send on a real Gmail page; the browser-window size fix; the remote-view rails on a phone.
* "AI summary: no Gmail account connected" is a setup step, not a bug — see the Gmail setup steps in the summary message.
* Nothing was committed.
