# Windows Terminal — Administrator commands

The NeuroDesk agent runs as the signed-in user without administrator rights (reported by `terminal.discover` as
`agent_elevated`). It never upgrades a command silently and never bypasses UAC.

## Flow

1. The user asks: "run `…` as administrator", "restart the Spooler service", or an installer needs it.
2. The chat explains why (risk level + reasons) and that **Windows will show its UAC prompt on the PC**, which must
   be approved there — a phone approval does not replace it. The user says "yes, run it".
3. PermissionEngine: action `elevate` / `service` (dangerous).
4. The agent runs `Start-Process <powershell> -Verb RunAs -ArgumentList -EncodedCommand …` and waits.
5. In the elevated process the command runs; it writes stdout, stderr, the exit code and
   `WindowsPrincipal.IsInRole(Administrator)` to files in a new temporary folder; the agent reads and deletes them.
6. Results:
   - UAC declined or cancelled → `elevation_denied`: "Not run." Nothing after it runs.
   - Finished → exit code and output, and "Administrator rights were checked in that process" — or a warning if the
     process turned out not to be elevated.
   - Not finished in time → `timeout`, "it may still be running" (not reported as success or failure).
7. The task, its approval and the outcome are in the task history and audit log.

Software installs: winget itself requests elevation when a machine-wide installer needs it (the same local UAC
prompt); a declined prompt makes the install fail, reported as such.

## Limits

- One UAC approval per administrator command; there is no long-lived elevated session (a non-elevated process
  cannot keep pipes to an elevated one).
- Cannot work while the PC is locked or nobody is at it (UAC needs a person). This is by design.
- Not executed in automated tests here: a UAC prompt needs a person at the PC.
