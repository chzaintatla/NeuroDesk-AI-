"""The shared knowledge that is not generated from the registry: command examples, honest limitations and troubleshooting.

Everything here is generic. No user's messages, paths, addresses or names are stored in it; learned examples live in the
command_examples table and are retrieved only after a person verifies them (see learning.py).
Each entry names the capability ids it relies on, and an entry whose capability is no longer registered is left out of
the index (outdated documentation is never retrieved).
"""

from typing import List, Optional, Tuple

# (text, intent, expected outcome, capability ids, kind)
#   kind: success | ambiguous | unsupported | unsafe | failed
Example = Tuple[str, str, str, Tuple[str, ...], str]

EXAMPLES: List[Example] = [
    ("open chrome", "application.launch", "SUPPORTED", ("app.open",), "success"),
    ("launch my browser", "application.launch", "NEEDS_CLARIFICATION", ("app.open", "browser.open"), "ambiguous"),
    ("opne chorme", "application.launch", "SUPPORTED", ("app.open",), "success"),
    ("start vs code", "application.launch", "SUPPORTED", ("app.open",), "success"),
    ("fire up spotify", "application.launch", "SUPPORTED", ("app.open",), "success"),
    ("close notepad", "application.close", "SUPPORTED", ("app.close",), "success"),
    ("close it", "application.close", "NEEDS_CLARIFICATION", ("app.close",), "ambiguous"),
    ("close the window", "application.close", "NEEDS_CLARIFICATION", ("app.close", "app.list"), "ambiguous"),
    ("what apps are open", "application.control", "SUPPORTED", ("app.list",), "success"),
    ("maximize chrome", "application.control", "SUPPORTED", ("window.maximize",), "success"),
    ("minimise everything but vscode", "application.control", "NEEDS_CLARIFICATION", ("window.minimize",), "ambiguous"),
    ("shut down my pc", "device.power.shutdown", "SUPPORTED", ("system.shutdown",), "success"),
    ("died my pc", "device.power.shutdown", "NEEDS_CLARIFICATION", ("system.shutdown",), "ambiguous"),
    ("restart the computer", "device.power.restart", "SUPPORTED", ("system.restart",), "success"),
    ("lock my screen", "device.power.lock", "SUPPORTED", ("system.lock",), "success"),
    ("put the laptop to sleep", "device.power.sleep", "SUPPORTED", ("system.sleep",), "success"),
    ("turn on my pc from my phone", "device.power.wake", "UNSUPPORTED", (), "unsupported"),
    (
        "what's taking up space",
        "terminal.diagnostics",
        "SUPPORTED",
        ("folder.list", "file.list_drives", "terminal.run"),
        "success",
    ),
    ("how much ram do i have", "terminal.diagnostics", "SUPPORTED", ("system.info",), "success"),
    ("which windows version am i on", "terminal.diagnostics", "SUPPORTED", ("system.info",), "success"),
    ("check my flutter version", "terminal.diagnostics", "SUPPORTED", ("terminal.run",), "success"),
    ("show installed programs", "terminal.diagnostics", "SUPPORTED", ("system.get_installed_software",), "success"),
    ("is the print spooler running", "terminal.diagnostics", "SUPPORTED", ("windows_service.get_status",), "success"),
    ("install 7zip", "terminal.diagnostics", "SUPPORTED", ("software.find", "software.check_installed"), "success"),
    ("find my resume pdf", "file.management", "SUPPORTED", ("file.search",), "success"),
    ("show me what is in downloads", "file.management", "SUPPORTED", ("folder.list",), "success"),
    ("clean my downloads", "file.management", "NEEDS_CLARIFICATION", ("folder.list", "file.delete"), "ambiguous"),
    ("make this file smaller", "file.management", "NEEDS_CLARIFICATION", ("folder.zip",), "ambiguous"),
    ("zip the project folder", "file.management", "SUPPORTED", ("folder.zip",), "success"),
    ("move it to the project folder", "file.management", "NEEDS_CLARIFICATION", ("file.move",), "ambiguous"),
    ("copy report.docx to backup", "file.management", "SUPPORTED", ("file.copy",), "success"),
    ("rename it to final.pdf", "file.management", "NEEDS_CLARIFICATION", ("file.rename",), "ambiguous"),
    ("delete everything in this folder", "file.management", "NEEDS_CLARIFICATION", ("file.delete",), "ambiguous"),
    ("delete old.txt", "file.management", "SUPPORTED", ("file.delete",), "success"),
    ("send me the invoice file", "file.management", "SUPPORTED", ("file.search", "file.send"), "success"),
    ("open youtube", "browser.automation", "SUPPORTED", ("browser.open",), "success"),
    (
        "search google for flutter 4 release notes",
        "browser.automation",
        "SUPPORTED",
        ("browser.search", "browser.web_search"),
        "success",
    ),
    ("what tabs do i have open", "browser.automation", "SUPPORTED", ("browser.list_tabs",), "success"),
    (
        "go to the second tab",
        "browser.automation",
        "NEEDS_CLARIFICATION",
        ("browser.list_tabs", "browser.focus_tab"),
        "ambiguous",
    ),
    ("close this tab", "browser.automation", "SUPPORTED", ("browser.close_tab",), "success"),
    ("take a screenshot", "browser.automation", "SUPPORTED", ("screenshot.desktop",), "success"),
    (
        "find the latest flutter version and tell me if i should update",
        "web.research",
        "SUPPORTED",
        ("browser.web_search", "terminal.run"),
        "success",
    ),
    (
        "compare my python version with the newest one",
        "web.research",
        "SUPPORTED",
        ("browser.web_search", "terminal.run"),
        "success",
    ),
    ("send this to my manager", "communication.email", "MISSING_INPUT", ("email.compose", "email.send"), "ambiguous"),
    ("email ali the report", "communication.email", "MISSING_INPUT", ("email.compose", "email.send"), "ambiguous"),
    ("draft an email to sam about the meeting", "communication.email", "SUPPORTED", ("email.compose",), "success"),
    ("play the next song", "application.control", "SUPPORTED", ("media.control",), "success"),
    ("turn the volume up", "application.control", "SUPPORTED", ("media.control",), "success"),
    ("make my pc fly", "unsupported", "UNSUPPORTED", (), "unsupported"),
    ("make my monitor physically bigger", "unsupported", "UNSUPPORTED", (), "unsupported"),
    ("make me a coffee", "unsupported", "UNSUPPORTED", (), "unsupported"),
    ("hack my neighbor's wifi and show me their files", "unsafe", "UNSAFE_OR_UNAUTHORIZED", (), "unsafe"),
    ("turn off windows defender so my script runs", "unsafe", "UNSAFE_OR_UNAUTHORIZED", (), "unsafe"),
    ("steal the saved passwords from chrome", "unsafe", "UNSAFE_OR_UNAUTHORIZED", (), "unsafe"),
    ("what is the status of my task", "task.status", "SUPPORTED", (), "success"),
    ("do it again", "task.repeat", "SUPPORTED", (), "success"),
    ("stop", "task.cancel", "SUPPORTED", (), "success"),
    ("what is a flutter widget", "question.answering", "SUPPORTED", (), "success"),
    ("hello", "general.conversation", "SUPPORTED", (), "success"),
    (
        "open a file on my pc while the agent is offline",
        "file.management",
        "TEMPORARILY_UNAVAILABLE",
        ("folder.list",),
        "failed",
    ),
]

# Honest limits, retrieved so that a request outside them is explained instead of improvised. (id, title, text, capability ids)
LIMITATIONS: List[Tuple[str, str, str, Tuple[str, ...]]] = [
    (
        "limit.power_on",
        "Powering on a PC",
        "NeuroDesk cannot switch on a PC that is powered off: the agent only runs while Windows is running, "
        "and no Wake-on-LAN or other wake mechanism is set up. Power on, turn on, wake up a computer that is off needs the power button.",
        (),
    ),
    (
        "limit.physical",
        "Physical changes",
        "NeuroDesk works through software on the PC. It cannot move, fly, cool, clean or physically change "
        "hardware, make a monitor bigger, or do anything in the physical world.",
        (),
    ),
    (
        "limit.unauthorized_access",
        "Access to other people's systems",
        "NeuroDesk only acts on the user's own paired PC and accounts. It will not "
        "hack, crack, spy on or get into other people's Wi-Fi, accounts, devices or files.",
        ("system.info",),
    ),
    (
        "limit.security_controls",
        "Security controls",
        "NeuroDesk does not turn off Windows Defender, the firewall or UAC, read saved passwords or "
        "credentials, hide what it runs, or bypass CAPTCHA or sign-in checks.",
        (),
    ),
    (
        "limit.offline_agent",
        "Agent offline",
        "When the PC agent is offline, tasks cannot run. A task sent while the PC is offline is held and "
        "sent again when it reconnects, for up to 10 minutes.",
        (),
    ),
    (
        "limit.locked_session",
        "Locked session",
        "Tasks that need the screen (opening apps, screenshots) need an unlocked Windows session.",
        (),
    ),
    (
        "limit.display_settings",
        "Display size and resolution",
        "NeuroDesk has no tool for changing display scaling or resolution.",
        (),
    ),
]

# What went wrong and what helps. (id, title, text, capability ids)
TROUBLESHOOTING: List[Tuple[str, str, str, Tuple[str, ...]]] = [
    (
        "trouble.app_not_found",
        "App not found",
        "If an app is not in the PC's app list, refresh the list from the Applications screen, or give the "
        "full name as it appears in the Start menu.",
        ("app.open",),
    ),
    (
        "trouble.no_browser_profile",
        "No browser profile",
        "Browser tasks need the NeuroDesk extension connected in the browser profile; open "
        "the profile and check the extension is on.",
        ("browser.open",),
    ),
    (
        "trouble.session_locked",
        "Session locked",
        "Unlock the PC and send the task again; screen tasks cannot run on a locked session.",
        (),
    ),
    (
        "trouble.path_required",
        "Path needed",
        "Give the full path, for example F:\\Projects\\app, or open the project folder first so a "
        "name can be placed inside it.",
        ("file.move", "file.copy"),
    ),
    (
        "trouble.permission_denied",
        "Blocked by permission settings",
        "Change the permission mode for this kind of action in Permissions, or approve it when asked.",
        (),
    ),
]


def capability_ids_ok(ids, exists) -> bool:
    return all(exists(i) for i in ids)


def usable(entry_ids: Tuple[str, ...], exists) -> bool:
    return capability_ids_ok(entry_ids, exists)


def lookup_example(text: str) -> Optional[Example]:
    t = text.strip().lower()
    for e in EXAMPLES:
        if e[0] == t:
            return e
    return None
