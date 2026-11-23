"""AI coding apps from the chat: Antigravity, Claude (desktop) and Claude Code.

  "open antigravity" / "open claude"                       launch it and check its window appeared
  "open F:\\Projects\\shop in antigravity"                    open that folder (verified by the window title)
  "open my shop project in antigravity"                    find folders named "shop" on the PC; ask if several
  "open this folder in claude"                             the project from this chat, or the PC's last folder
  "run this prompt in antigravity: build a login page"     Antigravity's own `chat -m agent` command, in the project
  "ask claude code to add signup validation"               Claude Code headless: live steps, permission prompts relayed
                                                           to the user, final result, changed files
  "continue" / "continue the task in that project"          Claude Code resumes its session; Antigravity gets "continue"
  "what changed?" / "is it done?"                           files changed in the project since the prompt
  "tell me if it asks for permission"                      says honestly which app can relay that

Every step is an ordinary task on the PC (permission check, queue, live progress, saved result in the chat).
The project and the Claude Code session are remembered in the chat, so follow-ups need no repeating.
Anything else returns None.
"""

import json
import re
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, Message, User
from app.services import device_state_service

_APP = r"(?P<app>antigravity|claude\s*code|claude(?:\s+desktop)?)"
OPEN_APP = re.compile(rf"^\s*(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?{_APP}(?:\s+app)?\s*[.!]*\s*$", re.I)
OPEN_FOLDER = re.compile(rf"^\s*(?:please\s+)?open\s+(?P<what>.+?)\s+(?:in|with|on)\s+{_APP}\s*[.!]*\s*$", re.I)
PROMPTS = [
    re.compile(
        rf"^\s*(?:please\s+)?run\s+(?:this|the|a|my)?\s*prompt\s+(?:in|on|with)\s+{_APP}\s*:\s*(?P<prompt>.+)$",
        re.I | re.S,
    ),
    re.compile(rf"^\s*(?:please\s+)?(?:ask|tell|have|get)\s+{_APP}\s+to\s+(?P<prompt>.+)$", re.I | re.S),
    re.compile(rf"^\s*in\s+{_APP}\s*[,:]\s*(?P<prompt>.+)$", re.I | re.S),
    re.compile(
        rf"^\s*(?:please\s+)?(?:send|give)\s+(?:this\s+)?(?:prompt\s+)?to\s+{_APP}\s*:\s*(?P<prompt>.+)$", re.I | re.S
    ),
]
CONTINUE = re.compile(
    r"^\s*(?:please\s+)?(?:continue|keep\s+going|resume|carry\s+on)(?:\s+(?:with\s+)?the\s+(?:task|work))?(?:\s+(?:in|on)\s+(?:that|the|this)\s+(?:project|folder))?(?:\s*[:,]\s*(?P<more>.+))?\s*[.!]*\s*$",
    re.I | re.S,
)
PROGRESS = re.compile(
    r"\b(?:is\s+it\s+(?:done|finished)|what(?:'s|\s+has|\s+did)?\s+(?:it\s+)?change[ds]?|check\s+(?:the\s+)?progress|how\s+is\s+it\s+going|what\s+files\s+changed)\b",
    re.I,
)
PERMISSION_Q = re.compile(r"\btell\s+me\s+(?:if|when)\b.*\b(?:permission|approv)", re.I)
_PATH = re.compile(r"[A-Za-z]:\\[^\"<>|?*\n]+")
_HERE = re.compile(
    r"^(?:it|this|that|here|the\s+same|(?:this|that|the|my|current)\s+(?:folder|project|directory|repo|workspace))$",
    re.I,
)
CHOICE = "dev_folder_choice"


def _app_key(raw: str, for_prompt: bool = False) -> str:
    raw = re.sub(r"\s+", " ", raw.lower().strip())
    if raw.startswith("antigravity"):
        return "antigravity"
    if raw == "claude code":
        return "claude_code"
    return "claude_code" if for_prompt else "claude_desktop"


import logging

log = logging.getLogger("neurodesk.dev_chat")
APP_NAMES = {"antigravity": "Antigravity", "claude_desktop": "Claude", "claude_code": "Claude Code"}


def _last(db: Session, conv: Conversation, kind: str) -> Optional[dict]:
    for m in (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant", Message.meta.isnot(None))
        .order_by(Message.id.desc())
        .limit(60)
    ):
        try:
            meta = json.loads(m.meta)
        except ValueError:
            continue
        if meta.get("kind") == kind:
            return meta
    return None


def _project(db: Session, conv: Conversation, device_id: int) -> Optional[str]:
    """The project this chat is about: the last one opened or prompted here, else the PC's last folder."""
    for kind in ("dev_run", "dev_project"):
        meta = _last(db, conv, kind)
        if meta and meta.get("folder"):
            return meta["folder"]
    state = device_state_service.get_state(db, device_id)
    folder = state.get("last_folder")
    return folder if isinstance(folder, str) and _PATH.match(folder) else None


async def _dispatch(
    db: Session,
    user: User,
    device_id: int,
    conv: Conversation,
    label: str,
    op: dict,
    purpose: dict,
    source: str,
    tool: str = "application",
    action: str = "open",
) -> Command:
    from app.services.dispatch_service import create_and_dispatch  # here: dispatch imports conversation services

    plan = {"agent_type": "dev_app", "tool": tool, "action": action, "target": label, **op, "purpose": purpose}
    return await create_and_dispatch(db, user, device_id, label, plan, source, conv.id)


async def _say(db, user, device_id, conv, text, options=None, plan=None):
    from app.services.email_chat import _say as say  # the same "answer / question with buttons" message

    return await say(db, user, device_id, conv, text, plan=plan, options=options)


async def handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
) -> Optional[Command]:
    if conv is None or device_id is None:
        return None
    answered = await _answer_choice(db, user, device_id, text, conv, source)
    if answered is not None:
        return answered

    if PERMISSION_Q.search(text):
        return await _say(
            db,
            user,
            device_id,
            conv,
            "With **Claude Code**, yes: every permission it asks for comes to you here and on your phone as Allow / Deny, "
            "and it waits for your answer (up to 15 minutes; no answer means no).\n\n"
            "**Antigravity** doesn't tell other programs when it asks for something, so I can't relay its prompts. "
            'Ask me "what changed?" to see its progress, and approve its prompts in its own window.\n\n'
            "Windows security prompts (UAC) can only be answered at the PC.",
        )

    m = OPEN_APP.match(text)
    if m:
        app = _app_key(m.group("app"))
        if app == "claude_code":
            return await _say(
                db,
                user,
                device_id,
                conv,
                'Claude Code runs in the background when you give it a task, e.g. "ask claude code to add a signup page".',
            )
        return await _dispatch(
            db,
            user,
            device_id,
            conv,
            f"Open {APP_NAMES[app]}",
            {"op": "open_app", "app": app},
            {"kind": "open_app", "app": app},
            source,
        )

    m = OPEN_FOLDER.match(text)
    if m:
        return await _with_folder(
            db, user, device_id, conv, m.group("what"), {"kind": "open_folder", "app": _app_key(m.group("app"))}, source
        )

    for pattern in PROMPTS:
        m = pattern.match(text)
        if m:
            app = _app_key(m.group("app"), for_prompt=True)
            prompt = m.group("prompt").strip()
            path = _PATH.search(prompt)
            what = path.group(0).strip() if path else "this project"
            return await _with_folder(
                db, user, device_id, conv, what, {"kind": "prompt", "app": app, "prompt": prompt}, source
            )

    run = _last(db, conv, "dev_run")
    if (
        run and CONTINUE.match(text) and run["app"] not in ("cursor", "vscode")
    ):  # only Claude Code and Antigravity have a session to continue
        more = (CONTINUE.match(text).group("more") or "").strip()
        intent = {
            "kind": "prompt",
            "app": run["app"],
            "prompt": more or "Continue the task.",
            "resume": run.get("session_id"),
        }
        return await _run(db, user, device_id, conv, run["folder"], intent, source)
    if run and PROGRESS.search(text):
        if run["app"] in IDES:
            return await _dispatch(
                db,
                user,
                device_id,
                conv,
                "Check what changed in the project",
                {"op": "changes", "folder": run["folder"], "since": run.get("since"), "app": run["app"]},
                {"kind": "changes", "folder": run["folder"], "app": run["app"]},
                source,
                action="status",
            )
        return await _say(
            db,
            user,
            device_id,
            conv,
            "The last Claude Code task has finished; its result and changed files are above. "
            'Say "continue" to give it more to do in the same session.',
        )
    return None


async def _with_folder(db, user, device_id, conv, what: str, intent: dict, source: str) -> Command:
    what = what.strip().strip("\"'")
    path = _PATH.search(what)
    if path:
        return await _run(db, user, device_id, conv, path.group(0).strip().rstrip("."), intent, source)
    if _HERE.match(what):
        folder = _project(db, conv, device_id)
        if folder:
            return await _run(db, user, device_id, conv, folder, intent, source)
        return await _ask_folder(
            db,
            user,
            device_id,
            conv,
            intent,
            'Which folder? Pick it on your PC, give its full path (e.g. F:\\Projects\\shop) or its name ("open my shop project in antigravity").',
        )
    name = re.sub(r"^(?:my|the|our)\s+", "", what, flags=re.I)
    name = re.sub(r"\s+(?:project|folder|directory|repo|workspace)$", "", name, flags=re.I).strip()
    return await _dispatch(
        db,
        user,
        device_id,
        conv,
        f'Find the "{name}" folder',
        {"op": "find_folders", "name": name},
        {"kind": "find", "name": name, "next": intent},
        source,
        action="status",
    )


BROWSE = "Browse folders on my PC"  # the phone app opens its PC folder picker for this button; any other app sends it as text


async def _ask_folder(db, user, device_id, conv, intent: dict, text: str) -> Command:
    """Ask which folder, with a Browse button; the next message that is a full path (the picker sends one) carries on with `intent`."""
    return await _say(
        db,
        user,
        device_id,
        conv,
        text,
        options=[BROWSE],
        plan={"type": CHOICE, "tool": "application", "action": "ask", "choices": [], "next": intent},
    )


async def _run(db, user, device_id, conv, folder: str, intent: dict, source: str) -> Command:
    app = intent["app"]
    if intent["kind"] == "open_folder":
        return await _dispatch(
            db,
            user,
            device_id,
            conv,
            f"Open {folder} in {APP_NAMES[app]}",
            {"op": "open_folder", "app": app, "folder": folder},
            {"kind": "open_folder", "app": app, "folder": folder},
            source,
        )
    prompt = intent["prompt"]
    # an AI agent that edits code: the "terminal" permission applies (asked first, by default)
    return await _dispatch(
        db,
        user,
        device_id,
        conv,
        f"{APP_NAMES[app]}: {prompt[:120]}",
        {"op": "prompt", "app": app, "folder": folder, "prompt": prompt[:8000], "resume": intent.get("resume")},
        {"kind": "prompt", "app": app, "folder": folder, "prompt": prompt[:300]},
        source,
        tool="terminal",
        action="run",
    )


async def _answer_choice(db, user, device_id, text, conv, source) -> Optional[Command]:
    pending = (
        db.query(Command)
        .filter(Command.conversation_id == conv.id, Command.status == "clarification_needed")
        .order_by(Command.id.desc())
        .first()
    )
    if pending is None:
        return None
    try:
        plan = json.loads(pending.execution_plan or "{}")
    except ValueError:
        return None
    if plan.get("type") != CHOICE:
        return None
    folders = plan.get("choices") or []
    picked = next((f for f in folders if f.lower() == text.strip().lower()), None)
    if picked is None and not folders:  # "which folder?" with the Browse button: a full path is the answer
        said = text.strip().strip("\"'")
        if re.fullmatch(r"[A-Za-z]:\\", said):  # a drive's root, as the picker sends it
            picked = said
        elif _PATH.fullmatch(said):
            picked = said.rstrip(" .\\")
    if picked is None:
        ordinal = re.match(r"^\s*(?:the\s+)?(first|second|third|fourth|fifth|1|2|3|4|5)\b", text, re.I)
        if ordinal:
            i = {"first": 0, "1": 0, "second": 1, "2": 1, "third": 2, "3": 2, "fourth": 3, "4": 3, "fifth": 4, "5": 4}[
                ordinal.group(1).lower()
            ]
            picked = folders[i] if i < len(folders) else None
    if picked is None:
        pending.status = "cancelled"
        db.commit()
        return None
    pending.status = "completed"
    db.commit()
    return await _run(db, user, device_id, conv, picked, plan["next"], source)


# ---------------------------------------------------------------- results from the PC

_CODES = {
    "not_installed": "",
    "unsupported": "",
    "bad_folder": "",
    "stopped": "",
    "agent_unavailable": "\n\nStart NeuroDesk on that PC (the desktop app starts the agent).",
}


async def on_result(db: Session, command: Command, status: str, output: str) -> bool:
    from app.services.email_chat import _result_message, _say as say

    try:
        plan = json.loads(command.execution_plan or "{}")
    except ValueError:
        return False
    if plan.get("agent_type") != "dev_app" or status not in ("completed", "failed"):
        return False
    try:
        data = json.loads(output or "{}")
    except ValueError:
        data = {"ok": False, "error": (output or "No answer from the PC.")[:300]}
    purpose = plan.get("purpose") or {}
    kind, app = purpose.get("kind"), purpose.get("app")
    name = APP_NAMES.get(app, "the app")
    user = db.query(User).filter(User.id == command.user_id).first()
    conv = (
        db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
        if command.conversation_id
        else None
    )

    if not data.get("ok"):
        text = str(data.get("error") or "It did not work.")[:600] + _CODES.get(data.get("code") or "", "")
        meta = {"error_code": data.get("code")}
        if kind == "prompt" and data.get("session_id"):
            meta.update(
                {"kind": "dev_run", "app": app, "folder": purpose.get("folder"), "session_id": data.get("session_id")}
            )
        await _result_message(db, command.user_id, command, "failed", text, meta)
        return True

    if kind == "open_app":
        text = (
            f"{name} is open."
            if data.get("verified")
            else f"I started {name}, but its window hasn't appeared yet. It may still be loading."
        )
        await _result_message(db, command.user_id, command, "completed", text)
        return True

    if kind == "find":
        folders = data.get("folders") or []
        nxt = purpose.get("next") or {}
        if not folders:
            await _result_message(
                db,
                command.user_id,
                command,
                "completed",
                f'I couldn\'t find a folder named "{purpose.get("name")}" in the usual places.',
            )
            if conv is not None and user is not None:
                await _ask_folder(
                    db,
                    user,
                    command.device_id,
                    conv,
                    nxt,
                    f"Pick the folder on your PC, or give its full path, e.g. F:\\Projects\\{purpose.get('name')}.",
                )
        elif len(folders) == 1 and conv is not None and user is not None:
            await _result_message(db, command.user_id, command, "completed", f"Found {folders[0]}.")
            await _run(db, user, command.device_id, conv, folders[0], nxt, "mobile")
        elif conv is not None and user is not None:
            await _result_message(
                db,
                command.user_id,
                command,
                "completed",
                f'Found {len(folders)} folders named "{purpose.get("name")}".',
            )
            await say(
                db,
                user,
                command.device_id,
                conv,
                "Which one?",
                options=folders,
                plan={"type": CHOICE, "tool": "application", "action": "ask", "choices": folders, "next": nxt},
            )
        return True

    if kind == "open_folder":
        folder = data.get("folder") or purpose.get("folder")
        text = (
            f"Opened {folder} in {name}."
            if data.get("verified")
            else f"I asked {name} to open {folder}, but couldn't confirm it: {data.get('note') or 'no matching window yet.'}"
        )
        await _result_message(
            db, command.user_id, command, "completed", text, {"kind": "dev_project", "app": app, "folder": folder}
        )
        return True

    if kind == "prompt" and app == "antigravity":
        folder = data.get("folder") or purpose.get("folder")
        text = (
            f"Sent the prompt to Antigravity's agent in **{folder}**"
            + (" (its window is open)." if data.get("window_verified") else ", but I couldn't see its window yet.")
            + "\n\nAntigravity doesn't report its progress or its permission prompts to other programs, so I can't tell you when "
            'it\'s done. Ask me "what changed?" to see the files it has changed so far, and answer its prompts in its own window.'
        )
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            text,
            {"kind": "dev_run", "app": "antigravity", "folder": folder, "since": data.get("since")},
        )
        return True

    if kind == "prompt":
        files = data.get("changed_files") or []
        parts = [str(data.get("result") or "Done.")[:3000]]
        if files:
            parts.append(
                "**Files changed:** "
                + ", ".join(f"`{f}`" for f in files[:30])
                + (f" and {len(files) - 30} more" if len(files) > 30 else "")
            )
        else:
            parts.append("No files were changed.")
        if data.get("denied"):
            parts.append("Not allowed (so not done): " + ", ".join(sorted(set(data["denied"]))))
        if data.get("cost_usd") is not None:
            parts.append(
                f'_Claude Code: {data.get("turns") or "?"} turns, about ${float(data["cost_usd"]):.2f}. Say "continue" to keep going in the same session._'
            )
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            "\n\n".join(parts),
            {
                "kind": "dev_run",
                "app": "claude_code",
                "folder": data.get("folder") or purpose.get("folder"),
                "session_id": data.get("session_id"),
                "changed_files": files[:200],
            },
        )
        return True

    if kind == "changes":
        files = data.get("changed_files") or []
        ide = IDE_NAMES.get(app or data.get("app") or "antigravity", "The IDE")
        running = f"{ide} is still open." if data.get("running") else f"{ide} is not open now."
        text = (
            f"{len(files)} file(s) changed since the prompt: " + ", ".join(f"`{f}`" for f in files[:40])
            if files
            else "No files have changed since the prompt yet."
        ) + f" {running}"
        await _result_message(db, command.user_id, command, "completed", text)
        return True
    if kind == "changes_followup":
        return await _followed_up(db, command, data, purpose)
    return False


# ---------------------------------------------------------------- following an IDE's agent after a task was typed into it

IDES = ("antigravity", "cursor", "vscode")
IDE_NAMES = {"antigravity": "Antigravity", "cursor": "Cursor", "vscode": "VS Code"}
FOLLOW_UP_FIRST = 45  # seconds before the first look at the project's files
FOLLOW_UP_EVERY = 60  # seconds between looks
FOLLOW_UP_MAX = 10  # looks in all (about ten minutes)
QUIET_TO_FINISH = 2  # looks in a row with nothing new before it is called finished


def schedule_follow_up(ctx: dict, delay: float) -> None:
    """Look at the project's files again after `delay` seconds. The IDE tells nobody when its agent is done, so the files are the evidence."""
    import asyncio

    try:
        asyncio.get_running_loop().create_task(_follow_up_later(ctx, delay))
    except RuntimeError:
        log.warning("no event loop to follow up the IDE task on")


async def _follow_up_later(ctx: dict, delay: float) -> None:
    import asyncio
    from app.database.db import SessionLocal

    await asyncio.sleep(delay)
    db = SessionLocal()
    try:
        user = db.query(User).filter(User.id == ctx["user_id"]).first()
        conv = db.query(Conversation).filter(Conversation.id == ctx["conv_id"]).first()
        if user is None or conv is None:
            return
        await _dispatch(
            db,
            user,
            ctx["device_id"],
            conv,
            "Check what the IDE's agent changed",
            {"op": "changes", "folder": ctx["folder"], "since": ctx["since"], "app": ctx["app"]},
            {
                "kind": "changes_followup",
                "app": ctx["app"],
                **{k: ctx[k] for k in ("folder", "since", "n", "last", "quiet", "user_id", "device_id", "conv_id")},
            },
            "system",
            action="status",
        )
    except Exception:
        log.exception("IDE follow-up failed")
    finally:
        db.close()


async def _followed_up(db, command, data: dict, p: dict) -> bool:
    """One look at the files: say so when something changed, say it looks finished after quiet looks, and plan the next look."""
    from app.services.email_chat import _result_message

    ide = IDE_NAMES.get(p.get("app"), "The IDE")
    n = int(p.get("n") or 0) + 1
    if not data.get("ok"):
        return True  # the PC did not answer: the user can still ask "what changed?"
    files = data.get("changed_files") or []
    count, last, quiet = len(files), int(p.get("last") or 0), int(p.get("quiet") or 0)
    nxt = {k: p[k] for k in ("user_id", "device_id", "conv_id", "app", "folder", "since")}
    listing = ", ".join(f"`{f}`" for f in files[:12]) + (f" and {count - 12} more" if count > 12 else "")
    if count != last:
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            f"{ide} is working: {count} file(s) changed so far: {listing}.",
            {"kind": "dev_progress", "count": count},
        )
        quiet = 0
    elif count:
        quiet += 1
        if quiet >= QUIET_TO_FINISH:
            await _result_message(
                db,
                command.user_id,
                command,
                "completed",
                f"{ide} looks finished: no new changes for {FOLLOW_UP_EVERY * QUIET_TO_FINISH} s. **{count} file(s) changed:** {listing}. "
                'Its answer is in its own window; say "what changed?" to look again.',
                {"kind": "dev_done", "count": count},
            )
            return True
    if n >= FOLLOW_UP_MAX:
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            (
                f"I stopped watching after about {FOLLOW_UP_MAX} minutes. {count} file(s) changed so far: {listing}."
                if count
                else f"I saw no file changes for about {FOLLOW_UP_MAX} minutes. {ide} may be waiting for you (a prompt, or a question), so look at its window."
            ),
        )
        return True
    if not data.get("running") and not count:
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            f"{ide} is not open any more and nothing changed, so I stopped watching.",
        )
        return True
    schedule_follow_up({**nxt, "n": n, "last": count, "quiet": quiet}, FOLLOW_UP_EVERY)
    return True
