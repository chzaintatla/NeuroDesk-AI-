# Windows Terminal — Software installation

## Source

The Windows Package Manager (winget, "winget" source). For common names NeuroDesk uses a known exact id
(AnyDesk → `AnyDesk.AnyDesk`, Git → `Git.Git`, VS Code → `Microsoft.VisualStudioCode`, 7-Zip, Chrome, Node.js LTS,
Python 3.13, PowerShell 7, …); anything else is searched and the user picks from the matches. Flutter has no official
winget package: the official instructions URL is given instead.

Before anything is installed, `winget show` is read and the chat shows: exact package id, version, publisher,
installer URL, whether winget has the installer's SHA256 (it refuses a mismatching download), license (installing
accepts it), the UAC note, and warnings for: non-https installer (install refused), installer host not one of the
publisher's own domains listed in the manifest, **remote-access software** (AnyDesk, TeamViewer…: can let someone
control the PC; NeuroDesk does not enable unattended access).

## Install (after "yes, install it")

1. Check first: winget's installed list (exact id) + the PC's app list. Already installed → "Already installed",
   nothing run.
2. `winget install --id <id> --exact --source winget --silent --accept-package-agreements --accept-source-agreements
   --disable-interactivity`, in a fresh PowerShell session, output streamed as progress.
3. Check again: winget's installed list and the app list (version, folder).
4. Status: Installed and verified · Installation completed but verification incomplete · Installed, but the
   installer reported an error · Already installed · Installation failed (with the reason: no internet, hash mismatch,
   disk space, another install running, not found, or the last installer lines) · Blocked: the administrator prompt
   was declined · Cancelled · Unknown (not finished in time — check before trying again).
5. Report: software, status, source / package / publisher, version, location, exit code (and hex), verification
   checks ✓/✗, restart needed, error. Nothing is retried automatically.

Update: the same with `winget upgrade`. Uninstall: confirmed first; verified by winget's list afterwards.

## Installer files

`software.validate_installer(path, sha256)` checks a downloaded `.exe/.msi/.msix`: Authenticode status and signer,
SHA256, and the expected hash if one is known. (Used for files the user points to; NeuroDesk does not download
installers outside winget.)

## Example: AnyDesk on this PC (2026-10-12, read-only checks executed)

`winget show AnyDesk.AnyDesk`: version 9.8.1, publisher AnyDesk Software GmbH, installer
`https://download.anydesk.com/AnyDesk.exe`, SHA256 present, vendor domain anydesk.com ✓, remote access ✓ (warned).
The actual installation was **not run** on this PC (it would install remote-access software without the owner asking).
