"""Apps on the PC from the chat: "show the apps installed on my PC", "which apps are running", "is Git installed",
"open Notepad", "open F:\\Fyp in VS Code", "minimize VS Code", "close the Notepad window".

Names are resolved against the PC's stored app list (and, for windows, a fresh look at what is open). Several
matches are offered as choices instead of guessed. Browsers' tabs and pages stay with browser_chat."""
import json
import re
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, InstalledApplication, User
from app.services import app_inventory_service as svc

SHOW_INSTALLED = re.compile(r"^\s*(?:show|list|what)\s+(?:me\s+)?(?:all\s+)?(?:the\s+)?(?:apps|applications|programs|software)\s+(?:are\s+)?(?:installed|on\s+(?:my|this|the)\s+pc)"
                            r"|^\s*(?:what|which)\s+(?:apps|applications|programs)\s+(?:are\s+|do\s+i\s+have\s+)?installed", re.I)
SHOW_RUNNING = re.compile(r"^\s*(?:show|list|which|what)\s+(?:me\s+)?(?:all\s+)?(?:the\s+)?(?:apps|applications|programs)\s+(?:that\s+)?(?:are\s+)?(?:currently\s+)?(?:running|open)"
                          r"|^\s*(?:show|list)\s+(?:me\s+)?(?:all\s+)?(?:the\s+)?open\s+(?:application\s+|app\s+)?windows"
                          r"|^\s*(?:what(?:'s|\s+is)|which\s+apps\s+are)\s+running(?:\s+in\s+the\s+background)?", re.I)
IS_INSTALLED = re.compile(r"^\s*(?:is|find\s+(?:out\s+)?whether|check\s+(?:if|whether))\s+(?P<name>.+?)\s+(?:is\s+)?installed\b", re.I)
OPEN_IN = re.compile(r"^\s*open\s+(?P<what>.+?)\s+in\s+(?P<app>vs\s*code|visual\s+studio\s+code|code)\s*[.!]*$", re.I)
OPEN = re.compile(r"^\s*(?:please\s+)?(?:open|launch|start|run)\s+(?:the\s+)?(?P<name>.+?)(?:\s+app(?:lication)?)?(?P<new>\s+(?:again|in\s+a\s+new\s+window))?\s*[.!]*$", re.I)
WINDOW = re.compile(r"^\s*(?P<verb>minimi[sz]e|maximi[sz]e|restore|close|focus|bring\s+up|bring|show|switch\s+to)\s+(?:the\s+|my\s+)?(?P<name>.+?)"
                    r"(?:\s+(?:app|application))?(?:\s+windows?)?(?:\s+to\s+(?:the\s+)?front)?\s*[.!]*$", re.I)
_VERB = {"minimize": "minimize", "minimise": "minimize", "maximize": "maximize", "maximise": "maximize", "restore": "restore", "close": "close",
         "focus": "focus", "bring up": "focus", "bring": "focus", "show": "focus", "switch to": "focus"}
CHOICE = "app_choice"
_NOT_APPS = re.compile(r"\b(tab|tabs|folder|file|files|drive|website|page|browser\s+window|chat|conversation|project)\b|\.[a-z]{2,4}$|^[a-z]:\\|https?://", re.I)


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", (s or "").lower()).strip()


def matches(db: Session, device_id: int, name: str) -> list:
    """Apps whose name is the one asked for (exact first, then whole-word contains); never a fuzzy guess."""
    want = _norm(re.sub(r"^(?:the|my)\s+", "", name, flags=re.I))
    if not want or len(want) < 2:
        return []
    alias = {"vs code": "visual studio code", "vscode": "visual studio code", "chrome": "google chrome", "edge": "microsoft edge",
             "explorer": "file explorer", "word": "word", "excel": "excel", "cmd": "command prompt"}.get(want, want)
    rows = db.query(InstalledApplication).filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id.isnot(None)).all()
    exact = [r for r in rows if _norm(r.name) in (want, alias)]
    if exact:
        return exact
    return [r for r in rows if re.search(rf"\b{re.escape(alias)}\b", _norm(r.name))]


async def _say(db, user, device_id, conv, text, options=None, plan=None, meta=None):
    from app.services.email_chat import _say as say
    return await say(db, user, device_id, conv, text, meta=meta, plan=plan, options=options)


async def handle(db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str) -> Optional[Command]:
    if conv is None or device_id is None:
        return None
    answered = await _answer_choice(db, user, device_id, text, conv, source)
    if answered is not None:
        return answered
    has_list = db.query(InstalledApplication).filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id.isnot(None)).first() is not None

    if SHOW_RUNNING.search(text):
        return await svc.dispatch(db, user, device_id, "running", {}, "See which apps are open on this PC", conv.id, {"kind": "running"}, source)
    if SHOW_INSTALLED.search(text):
        return await svc.dispatch(db, user, device_id, "installed", {}, "Find the apps installed on this PC", conv.id, {"kind": "installed"}, source)
    m = IS_INSTALLED.match(text)
    if m and has_list:
        return await _is_installed(db, user, device_id, conv, m.group("name"))
    if not has_list:
        return None  # nothing to resolve names against: the rest of NeuroDesk handles it

    m = OPEN_IN.match(text)
    if m:
        hits = [a for a in matches(db, device_id, "visual studio code")]
        if not hits:
            return await _say(db, user, device_id, conv, "Visual Studio Code is not in this PC's app list.")
        path = _path_from(db, device_id, m.group("what"))
        if not path:
            return await _say(db, user, device_id, conv, f"Which folder is \"{m.group('what')}\"? Send its full path, e.g. \"open F:\\Fyp\\neurodesk_mobile in VS Code\".")
        return await svc.dispatch(db, user, device_id, "open_with", {"app_id": hits[0].app_id, "path": path}, f"Open {path} in VS Code",
                                  conv.id, {"kind": "launch"}, source)
    m = WINDOW.match(text)
    if m and not _NOT_APPS.search(m.group("name")):
        hits = matches(db, device_id, m.group("name"))
        if hits:
            action = _VERB[re.sub(r"\s+", " ", m.group("verb").lower())]
            return await svc.dispatch(db, user, device_id, "running", {}, f"Find the {hits[0].name} windows", conv.id,
                                      {"kind": "running", "then": {"action": action, "app_ids": [h.app_id for h in hits], "name": hits[0].name}}, source)
    m = OPEN.match(text)
    if m and not _NOT_APPS.search(m.group("name")):
        hits = matches(db, device_id, m.group("name"))
        if len(hits) > 1:
            choices = [{"label": f"{h.name}" + (f" {h.version}" if h.version else "") + (f" — {h.publisher}" if h.publisher else "")
                        + (f" ({h.install_location})" if h.install_location else ""), "app_id": h.app_id} for h in hits[:8]]
            return await _say(db, user, device_id, conv, f"Several apps match \"{m.group('name')}\". Which one?",
                              options=[f"{i + 1}. {c['label']}" for i, c in enumerate(choices)],
                              plan={"type": CHOICE, "tool": "application", "action": "ask", "do": "launch", "choices": choices,
                                    "new_instance": bool(m.group("new"))})
        if hits:
            return await _launch(db, user, device_id, conv, hits[0], source, bool(m.group("new")))
    return None


async def _launch(db, user, device_id, conv, app: InstalledApplication, source, new_instance=False, chained=False):
    if not app.launchable:
        return await _say(db, user, device_id, conv, f"{app.name} is installed but has no registered way to be opened (it is not in the Start menu).")
    return await svc.dispatch(db, user, device_id, "launch", {"app_id": app.app_id, "new_instance": new_instance}, f"Open {app.name}",
                              conv.id, {"kind": "launch"}, source, chained=chained)


async def _is_installed(db, user, device_id, conv, name):
    hits = matches(db, device_id, name)
    inv = svc.list_state(db, device_id)
    when = f" (app list from {inv['refreshed_at'][:16].replace('T', ' ')} UTC)" if inv.get("refreshed_at") else ""
    if not hits:
        return await _say(db, user, device_id, conv, f"\"{name}\" is not in this PC's app list{when}. Some command-line tools are not listed as apps; "
                                                     f"to check it really runs, ask \"run {name.lower()} --version\".")
    lines = [f"- **{h.name}**" + (f" {h.version}" if h.version else " (version not recorded)") + (f" — {h.publisher}" if h.publisher else "")
             + (f" — {h.install_location}" if h.install_location else "") for h in hits[:5]]
    return await _say(db, user, device_id, conv, f"Yes, listed as installed{when}:\n" + "\n".join(lines)
                      + "\n\n_Being listed doesn't prove it starts; say \"open it\" or run its version command to check._")


def _path_from(db, device_id, what: str) -> Optional[str]:
    w = what.strip().strip("\"'")
    if re.match(r"^[a-z]:\\", w, re.I):
        return w
    from app.services import device_state_service
    state = device_state_service.get_state(db, device_id) or {}
    if re.search(r"\b(this|current|my)\s+(project|folder|workspace)\b", w, re.I) and state.get("workspace"):
        return state["workspace"]
    return None


async def _answer_choice(db, user, device_id, text, conv, source) -> Optional[Command]:
    pending = (db.query(Command).filter(Command.conversation_id == conv.id, Command.status == "clarification_needed")
               .order_by(Command.id.desc()).first())
    if pending is None:
        return None
    try:
        plan = json.loads(pending.execution_plan or "{}")
    except ValueError:
        return None
    if plan.get("type") != CHOICE:
        return None
    m = re.match(r"^\s*(?:the\s+)?(\d+)\b", text)
    choices = plan.get("choices") or []
    if not m or not 1 <= int(m.group(1)) <= len(choices):
        pending.status = "cancelled"
        db.commit()
        return None
    pending.status = "completed"
    db.commit()
    c = choices[int(m.group(1)) - 1]
    if plan.get("do") == "launch":
        app = db.query(InstalledApplication).filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id == c["app_id"]).first()
        if app is None:
            return await _say(db, user, device_id, conv, "That app is no longer in the list. Refresh the app list.")
        return await _launch(db, user, device_id, conv, app, source, plan.get("new_instance", False), chained=True)
    return await svc.dispatch(db, user, device_id, "window", {"hwnd": c["hwnd"], "pid": c["pid"], "action": plan["window_action"]},
                              f"{plan['window_action'].title()} \"{c['title'][:60]}\"", conv.id, {"kind": "window"}, source, chained=True)


# ---------------------------------------------------------------- results in the chat

async def on_result(db: Session, command: Command, plan: dict, status: str, data: dict) -> None:
    from app.services.email_chat import _result_message

    uid = command.user_id
    purpose = plan.get("purpose") or {}
    op = plan.get("op")
    if not data.get("ok"):
        text = str(data.get("error") or "It did not work.")[:500]
        if data.get("code") == "agent_unavailable":
            text += "\n\nStart NeuroDesk on the PC (the desktop app starts the agent)."
        await _result_message(db, uid, command, "failed", text, {"error_code": data.get("code")})
        return
    if op == "installed":
        apps = data.get("applications") or []
        cats: dict = {}
        for a in apps:
            cats[a.get("category") or "Other"] = cats.get(a.get("category") or "Other", 0) + 1
        lines = [f"**{len(apps)} apps installed** on this PC (Start menu and Windows' installed-programs list):"]
        lines += [f"- {c}: {n}" for c, n in sorted(cats.items(), key=lambda x: -x[1])]
        dev = [a["name"] for a in apps if a.get("category") == "Development"][:12]
        if dev:
            lines.append("\nDevelopment: " + ", ".join(dev))
        lines.append("\nThe full list, with versions and Open buttons, is on the Applications screen. Say \"open <app>\" to start one.")
        await _result_message(db, uid, command, "completed", "\n".join(lines) + (f"\n\n_{data['warning']}_" if data.get("warning") else ""),
                              {"kind": "app_list", "count": len(apps)})
        return
    if op == "running":
        groups = data.get("running") or []
        then = purpose.get("then")
        if then:
            user = db.query(User).filter(User.id == uid).first()
            conv = db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
            mine = [g for g in groups if g.get("app_id") in then["app_ids"]]
            wins = [w for g in mine for w in g["windows"]]
            command.status = "completed"
            db.commit()
            if not wins:
                if then["action"] == "focus":
                    app = db.query(InstalledApplication).filter(InstalledApplication.device_id == command.device_id,
                                                                InstalledApplication.app_id == then["app_ids"][0]).first()
                    if app is not None:
                        await _launch(db, user, command.device_id, conv, app, "mobile", chained=True)
                        return
                await _say(db, user, command.device_id, conv, f"{then['name']} has no open window right now.")
                return
            if len(wins) > 1:
                choices = [{"label": w["title"][:80] + f" ({w['state']})", "title": w["title"], "hwnd": w["hwnd"], "pid": w["pid"]} for w in wins[:10]]
                await _say(db, user, command.device_id, conv, f"{then['name']} has {len(wins)} windows open. Which one?",
                           options=[f"{i + 1}. {c['label']}" for i, c in enumerate(choices)],
                           plan={"type": CHOICE, "tool": "application", "action": "ask", "do": "window", "choices": choices, "window_action": then["action"]})
                return
            w = wins[0]
            await svc.dispatch(db, user, command.device_id, "window", {"hwnd": w["hwnd"], "pid": w["pid"], "action": then["action"]},
                               f"{then['action'].title()} \"{w['title'][:60]}\"", conv.id, {"kind": "window"}, chained=True)
            return
        lines = [f"**{len(groups)} app(s) with open windows**"]
        for g in groups:
            lines.append(f"- **{g['name']}**" + (" (in front)" if g.get("active") else "") + f" — {g['window_count']} window(s): "
                         + "; ".join(f"\"{w['title'][:50]}\" ({w['state']})" for w in g["windows"][:4]))
        lines.append("\nApps running only in the background (no window) are not listed. Say \"minimize <app>\" or \"bring <app> to front\".")
        await _result_message(db, uid, command, "completed", "\n".join(lines), {"kind": "app_running", "running": groups})
        return
    if op in ("launch", "open_with"):
        name = (data.get("app") or {}).get("name") or "The app"
        if data.get("already_running"):
            titles = "; ".join(f"\"{w['title'][:50]}\"" for g in data.get("running") or [] for w in g["windows"][:3])
            text = f"{name} is already open ({titles}). Say \"bring {name} to front\", or \"open {name} in a new window\"."
        elif data.get("verified"):
            w = data.get("window") or {}
            text = f"Opened {name}" + (f" — window \"{w.get('title')}\"" if w.get("title") else "") + (f" showing {data['path']}" if data.get("path") else "") + " (checked)."
        else:
            text = data.get("message") or f"Asked Windows to open {name}, but it could not be confirmed."
        await _result_message(db, uid, command, "completed", text, {"kind": "app_launch", "app": data.get("app"), "verified": bool(data.get("verified"))})
        return
    if op == "window":
        w = data.get("window") or data.get("closed") or {}
        action = (plan.get("args") or {}).get("action")
        if action == "close":
            text = f"Closed \"{w.get('title')}\" (checked)." if data.get("verified") else (data.get("message") or "The window is still open.")
        elif data.get("verified"):
            text = f"\"{w.get('title')}\" is now {'in front' if action == 'focus' else w.get('state')} (checked)."
        else:
            text = data.get("message") or f"\"{w.get('title')}\" did not change as asked."
        await _result_message(db, uid, command, "completed", text, {"kind": "app_window", "window": w, "verified": bool(data.get("verified"))})
