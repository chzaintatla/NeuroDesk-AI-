# Windows Terminal — Command Security

## Risk levels (`app/security/command_risk.py`)

| Level | Examples | What happens |
|---|---|---|
| low | `python --version`, `git status`, `ipconfig`, `Get-ChildItem`, `dir \| findstr x` | runs (permission action `read`, safe) |
| medium | `pip install`, `npm install`, `flutter pub get`, `mkdir`, redirects `>`, unknown programs | permission action `run` (sensitive): the user's terminal permission mode applies |
| high | services, registry, firewall / network, accounts, ACLs, scheduled tasks, software install / uninstall, `taskkill`, recursive deletes, `iwr … \| iex`, git force / hard reset | **always confirmed in the chat** with the reason, even with "always allow" |
| critical | format, diskpart / partitions, bcdedit, wiping, deleting drives / Windows / Program Files / Users, shutdown / restart, deleting backups, DROP DATABASE | always confirmed, reason shown |
| blocked | turning off Defender / firewall, credential stores (cmdkey, vault, lsass, SAM), hidden windows, clearing event logs | refused |

Every part of a chained line (`;`, `&&`, `||`, `|`, `&`, new lines) is judged; a harmless start cannot hide a
dangerous end. A redirect makes a "read" command medium. The same rules run for the desktop Terminal screen
(`POST /terminal/risk`), which also records each command it runs in the audit log (`POST /terminal/audit`).

## Other rules

- Only commands the user asked for. Commands from web pages, installer output or files are shown as text, never run.
- Commands are passed to the shell as data (PowerShell: base64 script block; cmd: one line); no string building
  with untrusted parts outside the command itself. Package ids, service names, folders and shells are validated
  (`[A-Za-z0-9.+_-]`, existing folders, an allowlist of shells).
- Each confirmation is for that exact command and is used once; a later "yes" does nothing; any new message in
  between voids it.
- A command in one session never runs in another; a busy session refuses a second command.
- Passwords are never typed by NeuroDesk into a waiting prompt (the chat says to type them on the PC).
- Output is capped at 2 MB per command; the chat shows the last 6 000 characters.
- Emergency Stop blocks new commands, installs and service changes at the agent.
