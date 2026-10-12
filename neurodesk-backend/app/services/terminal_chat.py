"""Terminals, software and Windows services from the chat.

    "show all available terminals"              "open PowerShell" / "open cmd in F:\\Fyp" / "create another PowerShell session"
    "show terminal sessions" / "switch to terminal 2" / "close terminal 3"
    "run `ipconfig`" / "run git status in terminal 2" / "run flutter doctor in cmd"
    "stop the running command" / "show the last command's output" / "answer y" (a command waiting for input)
    "run `…` as administrator"                  (Windows' UAC prompt on the PC; confirmed here first)
    "check my python version" / "check my dev tools"
    "install AnyDesk" / "update Git" / "uninstall 7-Zip"   (winget, exact package, shown and confirmed first)
    "install the dependencies in F:\\proj"      (looks at the project's files, then proposes the commands)
    "is the Spooler service running" / "restart the Spooler service"

Every step is a task for the PC (agent_type "terminal_op") through the normal pipeline (permissions, history,
progress). Commands are judged by app/security/command_risk.py: high and critical ones are always confirmed here
with the reason, blocked ones are refused. Sessions are numbered per chat; a number is kept as the session's id."""
import json
import re
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, Message, User
from app.security.command_risk import analyze

_KIND = r"(?P<kind>powershell\s*7|pwsh|windows\s+powershell|powershell|cmd|command\s+prompt)"
SHOW_TERMINALS = re.compile(r"^\s*(?:show|list|which|what)\s+(?:me\s+)?(?:all\s+)?(?:the\s+)?(?:available\s+)?(?:terminals|shells)(?:\s+are\s+(?:available|installed))?\b", re.I)
SHOW_SESSIONS = re.compile(r"^\s*(?:show|list)\s+(?:me\s+)?(?:all\s+)?(?:the\s+)?(?:running\s+|open\s+)?terminal\s+sessions?\b|^\s*(?:show|list)\s+(?:my\s+|the\s+)?(?:open\s+)?terminals\s+sessions?", re.I)
OPEN = re.compile(rf"^\s*(?:please\s+)?(?:open|start|create|launch|new)\s+(?:a\s+|an\s+)?(?:new\s+|another\s+)?(?:terminal\s+)?(?:session\s+(?:of|in|with)\s+)?{_KIND}(?:\s+(?:session|terminal|window))?(?:\s+(?:in|at)\s+(?P<cwd>.+?))?\s*[.!]*$", re.I)
SWITCH = re.compile(r"^\s*(?:switch|go|change)\s+to\s+(?:terminal|session)\s*(?:session\s+)?#?(?P<n>\d+)\s*[.!]*$|^\s*use\s+(?:terminal|session)\s+#?(?P<n2>\d+)\s*[.!]*$", re.I)
CLOSE = re.compile(r"^\s*(?:close|end|exit|kill)\s+(?:the\s+)?(?:terminal|session)\s*(?:session\s+)?#?(?P<n>\d+)\s*[.!]*$|^\s*close\s+(?:this|the\s+current)\s+terminal(?:\s+session)?\s*[.!]*$", re.I)
CANCEL = re.compile(r"^\s*(?:stop|cancel|abort|interrupt|kill)\s+(?:the\s+)?(?:running\s+|current\s+)?(?:command|process|task)(?:\s+in\s+terminal\s+(?P<n>\d+))?\s*[.!]*$|^\s*ctrl\s*\+?\s*c\s*$", re.I)
LAST_OUTPUT = re.compile(r"^\s*(?:show|what(?:'s|\s+is|\s+was))\s+(?:me\s+)?(?:the\s+)?(?:last|latest|previous)\s+(?:command(?:'s)?\s+)?output\b", re.I)
INPUT = re.compile(r"^\s*(?:answer|reply|type|send|enter)\s+[\"'`]?(?P<text>.{1,200}?)[\"'`]?(?:\s+(?:to|in)\s+(?:the\s+)?(?:terminal|command|prompt))?\s*$", re.I)
CWD = re.compile(r"^\s*(?:show|what(?:'s|\s+is))\s+(?:the\s+)?(?:current|working)\s+(?:directory|folder)\b|^\s*pwd\s*$", re.I)
RUN = re.compile(r"^\s*(?:please\s+)?(?:run|execute|exec)\s+(?:the\s+command\s+)?(?P<q>`+|\"|')?(?P<cmd>.+?)(?P=q)?"
                 rf"(?:\s+(?:in|on|using)\s+(?:terminal\s+#?(?P<n>\d+)|(?:the\s+|my\s+)?{_KIND}|(?:the\s+|my\s+)?(?P<dev>development|dev|current)\s+terminal))?"
                 r"(?P<admin>\s+(?:as|with)\s+(?:an?\s+)?admin(?:istrator)?(?:\s+rights|\s+privileges)?)?\s*[.!]*$", re.I)
VERSIONS = re.compile(r"^\s*(?:check|show|what(?:'s|\s+is))\s+(?:my\s+|the\s+)?(?P<tools>(?:python|flutter|git|node(?:\.?js)?|java|dart|npm|pip|dotnet|\.net|go|rust|cargo|docker|winget|powershell|(?:dev(?:elopment)?\s+)?tools?)(?:(?:\s*,\s*|\s+and\s+|\s+)(?:python|flutter|git|node(?:\.?js)?|java|dart|npm|pip|dotnet|\.net|go|rust|cargo|docker|winget|powershell))*)\s+versions?\b"
                      r"|^\s*(?:check|show)\s+(?:my\s+)?(?:dev(?:elopment)?\s+)?(?:tools|environment)\s*(?:versions?)?\s*[.!?]*$", re.I)
INSTALL = re.compile(r"^\s*(?:please\s+)?(?P<verb>install|update|upgrade|uninstall|remove)\s+(?P<name>(?!(?:the\s+)?(?:required\s+|project\s+|my\s+)?(?:packages|dependencies|deps)\b).+?)(?:\s+(?:on|to)\s+(?:my|this|the)\s+pc)?\s*[.!]*$", re.I)
DEPS = re.compile(r"^\s*(?:please\s+)?install\s+(?:the\s+)?(?:required\s+|project\s+|my\s+)?(?P<eco>flutter\s+|python\s+|node\s+|npm\s+|pip\s+)?(?:packages|dependencies|deps)(?:\s+(?:in|for)\s+(?:my\s+)?(?P<where>.+?))?\s*[.!]*$", re.I)
SVC_STATUS = re.compile(r"^\s*(?:is|check|show)\s+(?:the\s+)?(?P<name>[\w .-]{2,60}?)\s+service(?:\s+(?:running|status|state))?\s*[?.!]*$|^\s*(?:status|state)\s+of\s+(?:the\s+)?(?P<name2>[\w .-]{2,60}?)\s+service\s*[?.!]*$", re.I)
SVC_ACTION = re.compile(r"^\s*(?P<action>start|stop|restart)\s+(?:the\s+)?(?P<name>[\w .-]{2,60}?)\s+service\s*[.!]*$", re.I)
YES = re.compile(r"^\s*(?:yes|yeah|yep|ok(?:ay)?|sure|confirm|go\s+ahead|do\s+it|proceed)\b(?:[,.!]?\s*(?:run|install|uninstall|update|restart|stop|start|close)?\s*(?:it|them|the\s+command)?)?\s*[.!]*$", re.I)
NO = re.compile(r"^\s*(?:no|nope|cancel|don't|do\s+not|stop)\b", re.I)
CHOICE = "terminal_choice"
_TOOLS = {"python": "python", "flutter": "flutter", "git": "git", "node": "node", "nodejs": "node", "node.js": "node", "java": "java", "dart": "dart",
          "npm": "npm", "pip": "pip", "dotnet": "dotnet", ".net": "dotnet", "go": "go", "rust": "rustc", "cargo": "cargo", "docker": "docker",
          "winget": "winget", "powershell": "powershell"}
_DEV_TOOLS = ["python", "pip", "git", "node", "npm", "flutter", "dart", "java", "dotnet", "docker"]


def _shell(word: Optional[str]) -> Optional[str]:
    if not word:
        return None
    w = word.lower()
    return "pwsh" if ("7" in w or "pwsh" in w) else "cmd" if ("cmd" in w or "command" in w) else "powershell"


def _last(db: Session, conv: Conversation, *kinds) -> tuple:
    for m in (db.query(Message).filter(Message.conversation_id == conv.id, Message.role == "assistant", Message.meta.isnot(None))
              .order_by(Message.id.desc()).limit(80)):
        try:
            meta = json.loads(m.meta)
        except ValueError:
            continue
        if meta.get("kind") in kinds:
            return m, meta
    return None, None


def _sessions(db, conv) -> dict:
    _, meta = _last(db, conv, "terminal_sessions")
    return meta or {"kind": "terminal_sessions", "sessions": [], "selected": None}


async def _say(db, user, device_id, conv, text, options=None, plan=None, meta=None):
    from app.services.email_chat import _say as say
    return await say(db, user, device_id, conv, text, meta=meta, plan=plan, options=options)


async def dispatch(db: Session, user: User, device_id: int, conv: Optional[Conversation], op: str, args: dict, label: str, purpose: dict,
                   action: str, source: str = "mobile", chained: bool = False) -> Command:
    from app.services.dispatch_service import create_and_dispatch

    plan = {"agent_type": "terminal_op", "tool": "terminal", "action": action, "op": op, "args": args, "target": label, "purpose": purpose}
    if chained:
        plan["chained_from_allowed"] = True  # the user confirmed this exact step in the chat
    return await create_and_dispatch(db, user, device_id, label, plan, source, conv.id if conv else None)


async def handle(db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str) -> Optional[Command]:
    if conv is None or device_id is None:
        return None
    pending = await _pending(db, user, device_id, text, conv, source)
    if pending is not None:
        return pending
    st = _sessions(db, conv)

    if SHOW_TERMINALS.match(text):
        return await dispatch(db, user, device_id, conv, "discover", {}, "Find the terminals on this PC", {"kind": "discover"}, "list", source)
    if SHOW_SESSIONS.match(text):
        return await dispatch(db, user, device_id, conv, "list", {}, "Show the terminal sessions", {"kind": "list"}, "list", source)
    m = OPEN.match(text)
    if m:
        kind = _shell(m.group("kind"))
        cwd = _folder(db, device_id, m.group("cwd")) if m.group("cwd") else None
        if m.group("cwd") and not cwd:
            return await _say(db, user, device_id, conv, f"Which folder is \"{m.group('cwd')}\"? Give its full path, e.g. \"open PowerShell in F:\\Projects\\app\".")
        return await dispatch(db, user, device_id, conv, "create", {"type": kind, **({"cwd": cwd} if cwd else {})},
                              f"Open a {_NAMES[kind]} session" + (f" in {cwd}" if cwd else ""), {"kind": "create"}, "session", source)
    m = SWITCH.match(text)
    if m:
        n = int(m.group("n") or m.group("n2"))
        s = _by_n(st, n)
        if not s:
            return await _say(db, user, device_id, conv, f"There is no terminal {n} in this chat. Say \"show terminal sessions\".")
        st["selected"] = s["session_id"]
        return await _say(db, user, device_id, conv, f"Using terminal {n} ({s['name']}, {s.get('cwd') or ''}). Commands now run there.", meta=st)
    m = CLOSE.match(text)
    if m:
        s = _by_n(st, int(m.group("n"))) if m.group("n") else _selected(st)
        if not s:
            return await _say(db, user, device_id, conv, "Which terminal? Say \"show terminal sessions\" to see their numbers.")
        return await dispatch(db, user, device_id, conv, "close", {"session_id": s["session_id"]}, f"Close terminal {s['n']}", {"kind": "close", "n": s["n"]},
                              "session", source)
    m = CANCEL.match(text)
    if m:
        s = _by_n(st, int(m.group("n"))) if m.group("n") else _selected(st)
        if not s:
            return await _say(db, user, device_id, conv, "No terminal session is open in this chat, so there is nothing to stop.")
        return await dispatch(db, user, device_id, conv, "cancel", {"session_id": s["session_id"]}, f"Stop the command in terminal {s['n']}",
                              {"kind": "cancel", "n": s["n"]}, "session", source)
    if LAST_OUTPUT.match(text) or CWD.match(text):
        s = _selected(st)
        if not s:
            return await _say(db, user, device_id, conv, "No terminal session is open in this chat yet.")
        if CWD.match(text):
            return await _execute(db, user, device_id, conv, "(Get-Location).Path" if s["type"] != "cmd" else "cd", source, session=s)
        return await dispatch(db, user, device_id, conv, "output", {"session_id": s["session_id"]}, f"Output of terminal {s['n']}",
                              {"kind": "run", "n": s["n"]}, "read", source)
    m = INPUT.match(text)
    if m:
        _, last = _last(db, conv, "terminal_result")
        s = _selected(st)
        if last and last.get("state") == "waiting_for_input" and s and last.get("session_id") == s["session_id"]:
            return await dispatch(db, user, device_id, conv, "input", {"session_id": s["session_id"], "text": m.group("text")},
                                  f"Answer the prompt in terminal {s['n']}", {"kind": "input", "n": s["n"]}, "run", source)
    m = VERSIONS.match(text)
    if m:
        words = re.findall(r"python|flutter|git|node(?:\.?js)?|java|dart|npm|pip|dotnet|\.net|go|rust|cargo|docker|winget|powershell", (m.group("tools") or "").lower())
        tools = list(dict.fromkeys(_TOOLS[w.replace(".js", "js") if w not in _TOOLS else w] for w in words)) or _DEV_TOOLS
        return await dispatch(db, user, device_id, conv, "run_once", {"type": "powershell", "command": version_script(tools), "timeout": 120},
                              "Check " + ", ".join(tools) + " versions", {"kind": "versions", "tools": tools}, "read", source)
    m = DEPS.match(text)
    if m:
        folder = _folder(db, device_id, m.group("where")) if m.group("where") else _folder(db, device_id, "current project")
        if not folder:
            return await _say(db, user, device_id, conv, "Which project? Give its folder, e.g. \"install the dependencies in F:\\Projects\\app\".")
        return await dispatch(db, user, device_id, conv, "run_once", {"type": "powershell", "command": INSPECT_PROJECT, "cwd": folder, "timeout": 60},
                              f"Look at the project in {folder}", {"kind": "deps_inspect", "folder": folder, "eco": (m.group("eco") or "").strip().lower()}, "read", source)
    m = SVC_ACTION.match(text)
    if m:
        return await dispatch(db, user, device_id, conv, "svc_status", {"name": m.group("name").strip()}, f"Find the {m.group('name')} service",
                              {"kind": "svc_status", "then": m.group("action").lower()}, "read", source)
    m = SVC_STATUS.match(text)
    if m and not INSTALL.match(text):
        name = (m.group("name") or m.group("name2")).strip()
        return await dispatch(db, user, device_id, conv, "svc_status", {"name": name}, f"Check the {name} service", {"kind": "svc_status"}, "read", source)
    m = INSTALL.match(text)
    if m and not re.search(r"\b(pip|npm|pnpm|yarn|choco|scoop|winget)\b", m.group("name"), re.I):
        verb = {"remove": "uninstall", "upgrade": "update"}.get(m.group("verb").lower(), m.group("verb").lower())
        name = re.sub(r"^(?:the\s+)?(?:latest\s+)?", "", m.group("name").strip(), flags=re.I)
        return await dispatch(db, user, device_id, conv, "sw_find", {"name": name}, f"Find {name} in the Windows Package Manager",
                              {"kind": "sw_find", "verb": verb, "name": name}, "read", source)
    m = RUN.match(text)
    if m:
        cmd = m.group("cmd").strip().strip("`")
        if not cmd or len(cmd) > 4000:
            return None
        if m.group("n"):
            s = _by_n(st, int(m.group("n")))
            if not s:
                return await _say(db, user, device_id, conv, f"There is no terminal {m.group('n')} in this chat.")
        elif m.group("kind"):
            want = _shell(m.group("kind"))
            sel = _selected(st)
            s = sel if sel and sel["type"] == want else next((x for x in reversed(st["sessions"]) if x["type"] == want), None)
            if s is None:
                return await _execute(db, user, device_id, conv, cmd, source, kind=want, admin=bool(m.group("admin")))
        else:
            s = _selected(st)
        return await _execute(db, user, device_id, conv, cmd, source, session=s, admin=bool(m.group("admin")))
    return None


_NAMES = {"powershell": "Windows PowerShell", "pwsh": "PowerShell 7", "cmd": "Command Prompt"}


def _by_n(st: dict, n: int) -> Optional[dict]:
    return next((s for s in st["sessions"] if s["n"] == n), None)


def _selected(st: dict) -> Optional[dict]:
    return next((s for s in st["sessions"] if s["session_id"] == st.get("selected")), None) or (st["sessions"][-1] if st["sessions"] else None)


def _folder(db, device_id, raw: Optional[str]) -> Optional[str]:
    w = (raw or "").strip().strip("\"'")
    if re.match(r"^[a-z]:\\", w, re.I):
        return w.rstrip("\\") or w
    from app.services import device_state_service
    state = device_state_service.get_state(db, device_id) or {}
    if re.search(r"\b(this|current|my|the)\s+(project|folder|workspace)\b|^current\s+project$|^(my\s+)?project$", w, re.I):
        return state.get("workspace")
    return None


async def _execute(db, user, device_id, conv, cmd: str, source, session: Optional[dict] = None, kind: Optional[str] = None,
                   admin: bool = False, confirmed: bool = False) -> Command:
    risk = analyze(cmd)
    if risk.level == "blocked":
        return await _say(db, user, device_id, conv, f"NeuroDesk will not run that: it {risk.reasons[0]}.")
    where = f"terminal {session['n']} ({session['name']})" if session else (f"a new {_NAMES[kind or 'powershell']} process")
    if admin:
        args = {"type": (session or {}).get("type") or kind or "powershell", "command": cmd, **({"cwd": session["cwd"]} if session and session.get("cwd") else {})}
        if not confirmed:
            return await _say(db, user, device_id, conv,
                              f"Run as **administrator**:\n```\n{cmd}\n```\nRisk: **{risk.level}** — it {', '.join(risk.reasons)}.\n\n"
                              "Windows will show its **UAC prompt on the PC**; someone at the PC has to approve it there (it cannot be approved from the phone). "
                              "If it is declined, nothing runs. Each administrator command needs its own approval.\n\nSay **yes, run it** to continue.",
                              meta={"kind": "terminal_confirm", "op": "elevated", "args": args, "label": f"Run as administrator: {cmd[:80]}",
                                    "purpose": {"kind": "elevated", "risk": risk.level}, "action": "elevate"})
        return await dispatch(db, user, device_id, conv, "elevated", args, f"Run as administrator: {cmd[:80]}", {"kind": "elevated", "risk": risk.level},
                              "elevate", source, chained=True)
    if session:
        op, args = "execute", {"session_id": session["session_id"], "command": cmd, "timeout": 1800}
        purpose = {"kind": "run", "n": session["n"], "risk": risk.level}
    else:
        op, args = "run_once", {"type": kind or "powershell", "command": cmd, "timeout": 600}
        purpose = {"kind": "run", "n": None, "risk": risk.level}
    label = f"Run in {where}: {cmd[:80]}"
    if risk.confirm_in_chat and not confirmed:
        admin_note = "\n\nThis usually needs administrator rights; if it fails with \"access denied\", say \"run `…` as administrator\"." if risk.needs_admin else ""
        return await _say(db, user, device_id, conv,
                          f"This command is **{risk.level} risk** — it {', '.join(risk.reasons)}:\n```\n{cmd}\n```\nIt will run in {where}.{admin_note}\n\n"
                          "Say **yes, run it** to run exactly this, or \"no\".",
                          meta={"kind": "terminal_confirm", "op": op, "args": args, "label": label, "purpose": purpose, "action": risk.permission_action})
    return await dispatch(db, user, device_id, conv, op, args, label, purpose, risk.permission_action, source, chained=confirmed)


async def _pending(db, user, device_id, text, conv, source) -> Optional[Command]:
    """A yes / no to the last confirmation, or a number for the last choice — only if that question is the latest."""
    last_msg = (db.query(Message).filter(Message.conversation_id == conv.id, Message.role == "assistant").order_by(Message.id.desc()).first())
    if last_msg is None or not last_msg.meta:
        return None
    try:
        meta = json.loads(last_msg.meta)
    except ValueError:
        return None
    if meta.get("kind") == "terminal_confirm" and not meta.get("done"):
        if YES.match(text):
            meta["done"] = True
            last_msg.meta = json.dumps(meta)
            db.commit()
            return await dispatch(db, user, device_id, conv, meta["op"], meta["args"], meta["label"], meta["purpose"], meta.get("action") or "execute",
                                  source, chained=True)
        if NO.match(text):
            meta["done"] = True
            last_msg.meta = json.dumps(meta)
            db.commit()
            return await _say(db, user, device_id, conv, "OK, not run.")
    if meta.get("kind") == CHOICE and not meta.get("done"):
        m = re.match(r"^\s*(\d+)\s*$", text)
        if m and 1 <= int(m.group(1)) <= len(meta["choices"]):
            meta["done"] = True
            last_msg.meta = json.dumps(meta)
            db.commit()
            c = meta["choices"][int(m.group(1)) - 1]
            return await dispatch(db, user, device_id, conv, "sw_details", {"id": c["id"]}, f"Check the package {c['id']}",
                                  {"kind": "sw_details", "verb": meta.get("verb", "install")}, "read", source, chained=True)
    return None


def version_script(tools: list) -> str:
    names = ",".join(f"'{t}'" for t in tools if re.fullmatch(r"[a-z]+", t))
    return ("foreach ($t in @(" + names + ")) { $c = Get-Command $t -ErrorAction SilentlyContinue | Select-Object -First 1; "
            "if (-not $c) { \"$t|not found|\" } else { $flag = if ($t -in 'java') { '-version' } elseif ($t -in 'go') { 'version' } else { '--version' }; "
            "$v = (& $t $flag 2>&1 | Select-Object -First 1 | Out-String).Trim(); \"$t|$v|$($c.Source)\" } }")


INSPECT_PROJECT = ("$f = [ordered]@{}; foreach ($n in 'pubspec.yaml','requirements.txt','pyproject.toml','package.json','package-lock.json','yarn.lock',"
                   "'pnpm-lock.yaml','.venv','venv','pubspec.lock') { $f[$n] = Test-Path -LiteralPath $n }; "
                   "$f['flutter'] = [bool](Get-Command flutter -ErrorAction SilentlyContinue); $f['python'] = [bool](Get-Command python -ErrorAction SilentlyContinue); "
                   "$f['npm'] = [bool](Get-Command npm -ErrorAction SilentlyContinue); $f | ConvertTo-Json -Compress")


# ---------------------------------------------------------------- results

def _code(text: str, limit: int = 6000) -> str:
    t = (text or "").rstrip()
    if len(t) > limit:
        t = "…(earlier lines not shown)\n" + t[-limit:]
    return t.replace("```", "`\u200b``")


async def on_result(db: Session, command: Command, status: str, output: str) -> bool:
    from app.services.email_chat import _result_message

    try:
        plan = json.loads(command.execution_plan or "{}")
    except ValueError:
        return False
    if plan.get("agent_type") != "terminal_op" or status not in ("completed", "failed"):
        return False
    if not command.conversation_id:
        return True
    try:
        data = json.loads(output or "{}")
    except ValueError:
        data = {"ok": False, "error": (output or "No answer from the PC.")[:300]}
    purpose = plan.get("purpose") or {}
    kind, op, uid = purpose.get("kind"), plan.get("op"), command.user_id
    user = db.query(User).filter(User.id == uid).first()
    conv = db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
    st = _sessions(db, conv)

    if not data.get("ok") and op not in ("execute", "run_once", "output", "sw_install", "sw_uninstall", "svc_action"):
        code = data.get("code")
        text = str(data.get("error") or "It did not work.")[:600]
        if code == "no_session":
            st["sessions"] = [s for s in st["sessions"] if s["session_id"] != (plan.get("args") or {}).get("session_id")]
            text += " Say \"open PowerShell\" for a new one."
        if code == "agent_unavailable":
            text += "\n\nStart NeuroDesk on the PC (the desktop app starts the agent)."
        if code == "elevation_denied":
            text = "**Not run.** " + text
        await _result_message(db, uid, command, "failed", text, {**st, "error_code": code} if code == "no_session" else {"error_code": code})
        return True

    if kind == "discover":
        lines = ["**Terminals on this PC**"]
        for t in data.get("terminals") or []:
            if t.get("supported") is False:
                lines.append(f"- {t['name']}: not supported — {t.get('limitation')}")
            elif t.get("installed"):
                lines.append(f"- {t['name']} — {t.get('version') or 'version not reported'} ({t.get('exe')})")
            else:
                lines.append(f"- {t['name']}: not installed")
        lines.append(f"\nThe NeuroDesk agent runs {'as administrator' if data.get('agent_elevated') else 'without administrator rights'}; "
                     "administrator commands go through Windows' UAC prompt. Say \"open PowerShell\" or \"open cmd in F:\\…\".")
        await _result_message(db, uid, command, "completed", "\n".join(lines), {"kind": "terminal_list", "terminals": data.get("terminals")})
        return True
    if kind == "create":
        n = max([s["n"] for s in st["sessions"]] + [0]) + 1
        s = {"n": n, "session_id": data["session_id"], "type": data["type"], "name": data["name"], "cwd": data.get("cwd"), "pid": data.get("pid")}
        st["sessions"].append(s)
        st["selected"] = s["session_id"]
        await _result_message(db, uid, command, "completed",
                              f"Opened **terminal {n}** — {data['name']} (standard user, process {data.get('pid')}) in `{data.get('cwd')}`. "
                              "Commands now run there: say \"run `…`\".", st)
        return True
    if kind == "list":
        live = {s["session_id"]: s for s in data.get("sessions") or []}
        st["sessions"] = [{**s, "cwd": live[s["session_id"]].get("cwd")} for s in st["sessions"] if s["session_id"] in live]
        if not st["sessions"]:
            text = "No terminal sessions are open for this chat. Say \"open PowerShell\" or \"open cmd\"."
        else:
            text = "\n".join(["**Terminal sessions**"] + [
                f"{'▶ ' if s['session_id'] == st.get('selected') else ''}{s['n']}. {s['name']} — `{s.get('cwd')}` — "
                + ("running: " + (live[s['session_id']].get('active_command') or '')[:60] if live[s['session_id']].get("busy") else "idle")
                for s in st["sessions"]])
        await _result_message(db, uid, command, "completed", text, st)
        return True
    if kind == "close":
        st["sessions"] = [s for s in st["sessions"] if s["session_id"] != data.get("closed")]
        if st.get("selected") == data.get("closed"):
            st["selected"] = st["sessions"][-1]["session_id"] if st["sessions"] else None
        await _result_message(db, uid, command, "completed",
                              f"Closed terminal {purpose.get('n')}" + (" (checked: its process has ended)." if data.get("confirmed") else ".")
                              + (f" {len(st['sessions'])} other session(s) still open." if st["sessions"] else ""), st)
        return True
    if kind == "cancel":
        stopped = ", ".join(f"{p['name']} ({p['pid']})" for p in data.get("stopped") or []) or "nothing else"
        text = (f"Stopped the command in terminal {purpose.get('n')} — ended {stopped}." if data.get("confirmed") else
                "Asked it to stop, but it could not be confirmed that it ended.")
        if data.get("session_closed"):
            st["sessions"] = [s for s in st["sessions"] if s["n"] != purpose.get("n")]
            text += " The shell itself was busy, so the whole session was closed."
        text += " Anything it already changed stays changed."
        await _result_message(db, uid, command, "completed", text, st)
        return True
    if kind == "input":
        await _result_message(db, uid, command, "completed", "Sent. Say \"show the last command's output\" to see what it did next.")
        return True
    if kind in ("run", "versions"):
        if not data.get("ok"):
            await _result_message(db, uid, command, "failed", str(data.get("error") or "It did not run."), {"error_code": data.get("code")})
            return True
        if kind == "versions":
            return await _versions(db, uid, command, data, purpose)
        for s in st["sessions"]:
            if s["session_id"] == data.get("session_id"):
                s["cwd"] = data.get("cwd")
        state = data.get("state")
        head = {"completed": "✓ Finished", "failed": "✗ Failed", "timed_out": "⏱ Timed out (stopped)", "cancelled": "Stopped",
                "running": "Still running", "waiting_for_input": "⌨ Waiting for input"}.get(state, state)
        where = f"terminal {purpose['n']}" if purpose.get("n") else "a new process"
        parts = [f"**{head}** — exit code {data.get('exit_code') if data.get('exit_code') is not None else '—'}, {data.get('duration_s')} s, in {where} (`{data.get('cwd')}`)",
                 f"```\n> {_code(data.get('command') or '', 300)}\n{_code(data.get('stdout'))}\n```" if data.get("stdout") else f"`> {data.get('command', '')[:200]}` (no output)"]
        if data.get("stderr"):
            parts.append(f"Errors:\n```\n{_code(data['stderr'], 3000)}\n```")
        if data.get("truncated"):
            parts.append("_The output was very long; only part of it was kept._")
        if state == "waiting_for_input":
            parts.append("It is asking for something. Say \"answer …\" to type a reply (never a password: type those on the PC), or \"stop the running command\".")
        if state == "running":
            parts.append("Say \"show the last command's output\" to see more, or \"stop the running command\".")
        await _result_message(db, uid, command, "completed", "\n\n".join(parts),
                              {**st, "kind": "terminal_result", "session_id": data.get("session_id"), "state": state, "exit_code": data.get("exit_code")})
        return True
    if kind == "elevated":
        verified = data.get("elevated_verified")
        parts = [f"**{'✓ Finished' if data.get('exit_code') == 0 else '✗ Failed'} as administrator** — exit code {data.get('exit_code')}, {data.get('duration_s')} s. "
                 + ("Administrator rights were checked in that process." if verified else "**Warning: that process did NOT have administrator rights.**")]
        if data.get("stdout"):
            parts.append(f"```\n{_code(data['stdout'])}\n```")
        if data.get("stderr"):
            parts.append(f"Errors:\n```\n{_code(data['stderr'], 3000)}\n```")
        await _result_message(db, uid, command, "completed", "\n\n".join(parts), {"kind": "terminal_admin_result", "verified": bool(verified)})
        return True
    if kind == "deps_inspect":
        return await _deps_plan(db, user, command, conv, data, purpose)
    if kind == "sw_find":
        return await _sw_found(db, user, command, conv, data, purpose)
    if kind == "sw_details":
        return await _sw_confirm(db, user, command, conv, {**data, "verb": purpose.get("verb", "install")})
    if kind in ("sw_install", "sw_uninstall"):
        return await _sw_report(db, uid, command, data, kind)
    if kind == "svc_status":
        return await _svc(db, user, command, conv, data, purpose)
    if kind == "svc_action":
        text = (f"The {data.get('service')} service is now **{data.get('state')}** (checked)." if data.get("verified")
                else f"The {data.get('service')} service is {data.get('state')}, not as asked. {data.get('error') or ''}")
        await _result_message(db, uid, command, "completed" if data.get("verified") else "failed", text)
        return True
    await _result_message(db, uid, command, "completed", "Done.")
    return True


async def _versions(db, uid, command, data, purpose):
    from app.services.email_chat import _result_message
    rows = []
    for line in (data.get("stdout") or "").splitlines():
        parts = line.split("|")
        if len(parts) >= 2:
            name, ver, path = parts[0], parts[1], (parts[2] if len(parts) > 2 else "")
            if ver == "not found":
                rows.append(f"- **{name}**: not found on the PATH")
            elif re.search(r"was not found; run without arguments to install from the Microsoft Store", ver):
                rows.append(f"- **{name}**: only the Microsoft Store shortcut is on the PATH (Python itself is not installed there) — {path}")
            else:
                rows.append(f"- **{name}**: {ver} — `{path}`")
    text = "**Versions on the PC** (each tool run with its version flag):\n" + "\n".join(rows or ["(no answer)"])
    await _result_message(db, uid, command, "completed", text, {"kind": "terminal_versions"})
    return True


async def _deps_plan(db, user, command, conv, data, purpose):
    from app.services.email_chat import _result_message
    folder = purpose["folder"]
    try:
        f = json.loads((data.get("stdout") or "{}").strip().splitlines()[-1])
    except (ValueError, IndexError):
        await _result_message(db, user.id, command, "failed", f"Could not look inside {folder}: {data.get('stderr') or 'no answer'}")
        return True
    eco = purpose.get("eco") or ""
    steps, notes = [], []
    if f.get("pubspec.yaml") and (not eco or "flutter" in eco):
        if f.get("flutter"):
            steps.append("flutter pub get")
        else:
            notes.append("pubspec.yaml found, but Flutter is not on the PATH (see https://docs.flutter.dev/get-started/install/windows).")
    if (f.get("requirements.txt") or f.get("pyproject.toml")) and (not eco or eco in ("python", "pip")):
        venv = ".venv" if f.get(".venv") else "venv" if f.get("venv") else None
        if not f.get("python") and not venv:
            notes.append("Python files found, but Python is not on the PATH.")
        else:
            py = f".\\{venv}\\Scripts\\python.exe" if venv else ".\\.venv\\Scripts\\python.exe"
            if not venv:
                steps.append("python -m venv .venv")
                notes.append("No virtual environment exists yet, so one is created in .venv (packages are not installed into the system Python).")
            steps.append(f"& {py} -m pip install -r requirements.txt" if f.get("requirements.txt") else f"& {py} -m pip install -e .")
    if f.get("package.json") and (not eco or eco in ("node", "npm")):
        if f.get("npm"):
            steps.append("npm ci" if f.get("package-lock.json") else "npm install")
        else:
            notes.append("package.json found, but npm is not on the PATH.")
    found = [k for k in ("pubspec.yaml", "requirements.txt", "pyproject.toml", "package.json") if f.get(k)]
    if not steps:
        await _result_message(db, user.id, command, "completed", f"In `{folder}` I found {', '.join(found) or 'no dependency file'}; nothing to install. " + " ".join(notes))
        return True
    cmd = "; ".join(steps)
    await _result_message(db, user.id, command, "completed", f"In `{folder}` I found: {', '.join(found)}.")
    await _say(db, user, command.device_id, conv,
               f"Plan (runs in `{folder}`, downloads packages from their registries):\n```\n" + "\n".join(steps) + "\n```\n" + (" ".join(notes) + "\n\n" if notes else "")
               + "Say **yes, run it** to start; output appears here as it runs.",
               meta={"kind": "terminal_confirm", "op": "run_once", "args": {"type": "powershell", "command": cmd, "cwd": folder, "timeout": 1800},
                     "label": f"Install dependencies in {folder}", "purpose": {"kind": "run", "n": None, "risk": "medium"}, "action": "run"})
    return True


async def _sw_found(db, user, command, conv, data, purpose):
    from app.services.email_chat import _result_message
    if not data.get("ok"):
        await _result_message(db, user.id, command, "failed", str(data.get("error")))
        return True
    if data.get("official_instructions"):
        await _result_message(db, user.id, command, "completed", data["message"] + " NeuroDesk doesn't install it automatically.")
        return True
    cands = data.get("candidates") or []
    if not cands:
        await _result_message(db, user.id, command, "completed", f"\"{purpose['name']}\" was not found in the Windows Package Manager. "
                                                                 "Give the exact product name, or install it from its official website yourself.")
        return True
    if data.get("exact") and len(cands) == 1:
        await _result_message(db, user.id, command, "completed", f"Found {cands[0].get('name')} ({cands[0].get('id')}).")
        return await _sw_confirm(db, user, command, conv, {**cands[0], "verb": purpose.get("verb", "install")})
    choices = [{"id": c["id"], "label": f"{c.get('name')} — {c['id']} {c.get('version') or ''}".strip()} for c in cands[:8]]
    await _result_message(db, user.id, command, "completed", f"{len(cands)} package(s) match \"{purpose['name']}\".")
    await _say(db, user, command.device_id, conv, "Which one? (say its number)", options=[f"{i + 1}. {c['label']}" for i, c in enumerate(choices)],
               plan={"type": CHOICE, "tool": "terminal", "action": "ask"},
               meta={"kind": CHOICE, "choices": choices, "verb": purpose.get("verb", "install")})
    return True


async def _sw_confirm(db, user, command, conv, info):
    verb = info.get("verb", "install")
    pkg = info.get("id")
    warn = []
    if not info.get("installer_https", str(info.get("installer_url", "")).startswith("https://")):
        warn.append("⚠️ The installer address is not https.")
    if info.get("installer_from_vendor_domain") is False:
        warn.append(f"⚠️ The installer is downloaded from {info.get('installer_host')}, which is not one of the publisher's own sites ({', '.join(info.get('vendor_domains') or []) or 'none listed'}).")
    if info.get("remote_access"):
        warn.append("⚠️ This is **remote-access** software: once installed and running, it can let someone else see and control this PC. "
                    "NeuroDesk does not turn on unattended access or set passwords.")
    lines = [f"**{verb.title()} {info.get('name')}**",
             f"- Package: `{pkg}` from the Windows Package Manager (winget source)",
             f"- Version: {info.get('version') or 'latest'}", f"- Publisher: {info.get('publisher') or 'not stated'}",
             f"- Installer: {info.get('installer_url') or 'per the package'}" + (" (SHA256 checked by winget before it runs)" if info.get("installer_sha256") else ""),
             f"- License: {info.get('license') or 'not stated'} — installing accepts the package's license agreement",
             "- Administrator: if the installer needs it, Windows shows its **UAC prompt on the PC**; it must be approved there."]
    if verb == "uninstall":
        lines = [f"**Uninstall {info.get('name')}** (`{pkg}`) with the Windows Package Manager. Its program files are removed; your own data may stay."]
    text = "\n".join(lines + ([""] + warn if warn else []) + ["", f"Say **yes, {verb} it** to continue, or \"no\"."])
    op = {"install": "sw_install", "update": "sw_install", "uninstall": "sw_uninstall"}[verb]
    await _say(db, user, command.device_id, conv, text,
               meta={"kind": "terminal_confirm", "op": op, "args": {"id": pkg, **({"upgrade": True} if verb == "update" else {})},
                     "label": f"{verb.title()} {info.get('name')} ({pkg})", "purpose": {"kind": op, "name": info.get("name")},
                     "action": "uninstall" if verb == "uninstall" else "install"})
    return True


_STATUS = {"installed_verified": "Installed and verified", "installed_unverified": "Installation completed but verification incomplete",
           "installed_with_errors": "Installed, but the installer reported an error", "already_installed": "Already installed",
           "failed": "Installation failed", "cancelled": "Cancelled", "blocked_by_uac": "Blocked: the administrator prompt was declined",
           "unknown": "Unknown (it did not finish in time; check before trying again)", "uninstalled_verified": "Uninstalled and verified",
           "still_installed": "Still installed (uninstall did not complete)"}


async def _sw_report(db, uid, command, data, kind):
    from app.services.email_chat import _result_message
    pkg = data.get("package") or {}
    ver = data.get("verification") or {}
    wg = ver.get("winget") or {}
    app = (ver.get("apps") or [{}])[0]
    status = data.get("status") or ("failed" if not data.get("ok") else "")
    lines = ["**Software report**", f"- Software: {pkg.get('name') or (command.command or '')}",
             f"- Status: **{_STATUS.get(status, status)}**",
             f"- Source: Windows Package Manager, package `{pkg.get('id')}` ({pkg.get('publisher') or 'publisher not stated'})" if pkg else None,
             f"- Version: {wg.get('version') or app.get('version') or 'not detected'}",
             f"- Location: {app.get('install_location') or 'not detected'}",
             f"- Installer exit code: {data.get('exit_code')} ({data.get('exit_code_hex')})" if data.get("exit_code") is not None else None,
             "- Verification: winget's installed list" + (" ✓" if wg else " ✗") + ", Windows' app list" + (" ✓" if ver.get("apps") else " ✗"),
             "- Restart: the installer asked for a restart" if data.get("requires_restart") else None,
             f"- Error: {data.get('error')}" if data.get("error") else None]
    text = "\n".join(l for l in lines if l)
    if status == "failed" and data.get("output_tail"):
        text += f"\n\nLast installer output:\n```\n{_code(data['output_tail'], 1500)}\n```\nNothing was retried automatically; say \"install … \" again after fixing the cause."
    await _result_message(db, uid, command, "completed" if data.get("ok") else "failed", text, {"kind": "software_report", "status": status})
    return True


async def _svc(db, user, command, conv, data, purpose):
    from app.services.email_chat import _result_message
    if not data.get("ok"):
        await _result_message(db, user.id, command, "failed", str(data.get("error")))
        return True
    svcs = data.get("services") or []
    lines = [f"- **{s['DisplayName']}** (`{s['Name']}`): {s['State']}, starts {s['StartMode']}" + (" — core Windows service" if s.get("critical") else "") for s in svcs]
    await _result_message(db, user.id, command, "completed", "\n".join(lines))
    then = purpose.get("then")
    if then and len(svcs) == 1:
        s = svcs[0]
        crit = ("\n\n⚠️ This is a **core Windows service**: stopping or restarting it can break networking, security, updates or sign-in "
                "until it runs again." if s.get("critical") else "")
        await _say(db, user, command.device_id, conv,
                   f"**{then.title()}** the {s['DisplayName']} service (`{s['Name']}`, now {s['State']}). This needs administrator rights, so Windows "
                   f"shows its UAC prompt on the PC.{crit}\n\nSay **yes, {then} it** to continue.",
                   meta={"kind": "terminal_confirm", "op": "svc_action", "args": {"name": s["Name"], "action": then}, "label": f"{then.title()} the {s['Name']} service",
                         "purpose": {"kind": "svc_action"}, "action": "service"})
    elif then:
        await _say(db, user, command.device_id, conv, "Several services match; say the exact service name (the one in `code`).")
    return True
