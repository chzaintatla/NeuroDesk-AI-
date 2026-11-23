"""ConversationContextResolver and live system context.

`gather()` reads what is true right now from the services that own it (connection manager, device state, app list,
the conversation's own tasks). Nothing here is guessed by a vector search: every fact is tagged with where it came
from. `resolve()` fills in "it", "that file", "the project folder", "again" from that evidence, and when a reference
has several possible targets it says so instead of picking one.
"""

import json
import re
from dataclasses import dataclass, field
from typing import List, Optional

from sqlalchemy.orm import Session

from app.database.models import Command, InstalledApplication, Message, TaskExecution
from app.services import device_state_service
from app.websocket.manager import manager

_PATH = re.compile(r'[A-Za-z]:\\[^<>:"|?*\r\n\t]{1,300}')


@dataclass
class LiveContext:
    device_id: Optional[int] = None
    online: Optional[bool] = None  # None = unknown (no device chosen)
    locked: bool = False
    state: dict = field(default_factory=dict)
    installed: List[str] = field(default_factory=list)
    app_list_known: bool = False
    last_command: Optional[dict] = None  # {"id","status","text","tool","arguments","output"}
    recent_paths: List[str] = field(default_factory=list)  # newest first, from this chat's own tasks
    messages: List[dict] = field(default_factory=list)  # [{"role","content"}] oldest first

    @property
    def open_apps(self) -> List[str]:
        return [a for a in (self.state.get("open_applications") or []) if a]

    @property
    def active_app(self) -> str:
        return str(self.state.get("active_application") or "")

    @property
    def workspace(self) -> str:
        return str(self.state.get("workspace") or self.state.get("claude_workspace") or "")


def gather(
    db: Session, device_id: Optional[int], conversation_id: Optional[int], message_limit: int = 24
) -> LiveContext:
    ctx = LiveContext(device_id=device_id)
    if device_id is not None:
        ctx.online = bool(manager.has_desktop(device_id))
        ctx.state = device_state_service.get_state(db, device_id)
        ctx.locked = ctx.state.get("session") == "locked"
        rows = (
            db.query(InstalledApplication)
            .filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id.isnot(None))
            .all()
        )
        ctx.installed = [r.name for r in rows if r.name]
        ctx.app_list_known = bool(rows)
    if conversation_id:
        msgs = (
            db.query(Message)
            .filter(Message.conversation_id == conversation_id, Message.message_type.in_(["text", "result"]))
            .order_by(Message.id.desc())
            .limit(message_limit)
            .all()
        )
        ctx.messages = [{"role": m.role, "content": m.content or ""} for m in reversed(msgs)]
        cmds = (
            db.query(Command)
            .filter(Command.conversation_id == conversation_id)
            .filter(~Command.status.in_(["clarification_needed"]))
            .order_by(Command.id.desc())
            .limit(12)
            .all()
        )
        for c in cmds:
            try:
                plan = json.loads(c.execution_plan or "{}")
            except Exception:
                plan = {}
            if ctx.last_command is None and plan.get("registry_tool"):
                ex = (
                    db.query(TaskExecution)
                    .filter(TaskExecution.command_id == c.id)
                    .order_by(TaskExecution.id.desc())
                    .first()
                )
                ctx.last_command = {
                    "id": c.id,
                    "status": c.status,
                    "text": c.command,
                    "tool": plan.get("registry_tool"),
                    "arguments": plan.get("arguments") or {},
                    "output": (ex.result if ex else "") or "",
                }
            for p in _paths_in(plan):
                if p not in ctx.recent_paths:
                    ctx.recent_paths.append(p)
    return ctx


def _paths_in(plan: dict) -> List[str]:
    found: List[str] = []
    args = plan.get("arguments") or {}
    for key in ("path", "source", "destination", "folder", "root"):
        v = args.get(key)
        if isinstance(v, str):
            found += _PATH.findall(v)
    for key in ("open_path", "target"):
        v = plan.get(key)
        if isinstance(v, str):
            found += _PATH.findall(v)
    return [p.rstrip() for p in found]


# ------------------------------------------------------------------ references

APP_VERB = r"(?P<verb>close|quit|exit|minimi[sz]e|maximi[sz]e|focus|switch\s+to|kill|shut)"
APP_PRONOUN = re.compile(
    rf"^\s*(?:please\s+)?{APP_VERB}\s+(?P<ref>it|this|that|the\s+window|that\s+window|this\s+window|the\s+app|that\s+app|this\s+app|the\s+application|window|the\s+previous\s+one|previous\s+one)\s*[.!]*\s*$",
    re.I,
)
FILE_VERB = r"(?P<verb>move|copy|delete|remove|rename|send|zip|open|read|show)"
FILE_PRONOUN = re.compile(
    rf"^\s*(?:please\s+)?{FILE_VERB}\s+(?P<ref>this\s+file|that\s+file|the\s+file|this\s+folder|that\s+folder|the\s+folder|it|this|that)(?P<rest>\s+(?:to|into|in|as|with|on|from|at)\b.*)?\s*[.!]*$",
    re.I,
)
PROJECT_FOLDER = re.compile(
    r"\b(?:the\s+|my\s+|this\s+)?(?:project|workspace)\s+(?:folder|directory|dir)\b|\bthe\s+project\b", re.I
)
REPEAT = re.compile(
    r"^\s*(?:please\s+)?(?:do\s+(?:it|that|this)\s+again|again|repeat(?:\s+(?:it|that|this|the\s+last\s+(?:one|task|command)))?|same\s+(?:as\s+before|again)|one\s+more\s+time|run\s+(?:it|that)\s+again)\s*[.!]*\s*$",
    re.I,
)


@dataclass
class Resolution:
    status: str = "none"  # none | resolved | ambiguous | unresolved | unavailable
    kind: str = ""  # app | file | repeat
    value: Optional[str] = None
    candidates: List[str] = field(default_factory=list)
    resolved_text: Optional[str] = None
    repeat_call: Optional[dict] = None
    source: str = "unknown"  # live_state | conversation | unknown
    question: Optional[str] = None
    missing: List[str] = field(default_factory=list)
    template: Optional[str] = None  # "close {app}": how a user's answer completes the request


def _quote(p: str) -> str:
    return f'"{p}"' if " " in p else p


def resolve(text: str, ctx: LiveContext) -> Resolution:
    t = text.strip()

    if REPEAT.match(t):
        last = ctx.last_command
        if last and last["status"] in ("completed", "failed", "cancelled", "denied"):
            return Resolution(
                status="resolved",
                kind="repeat",
                source="conversation",
                repeat_call={"tool": last["tool"], "arguments": last["arguments"]},
                value=last["text"],
            )
        return Resolution(
            status="unresolved",
            kind="repeat",
            source="unknown",
            missing=["task"],
            question="What should I repeat? I don't see an earlier task in this chat.",
        )

    m = APP_PRONOUN.match(t)
    if m:
        verb = re.sub(r"\s+", " ", m.group("verb").lower())
        verb = {"quit": "close", "exit": "close", "kill": "close", "shut": "close"}.get(verb, verb)
        vague_window = bool(re.search(r"window|previous", m.group("ref"), re.I))
        apps = ctx.open_apps
        active = ctx.active_app
        if ctx.online is False and not apps and not active:
            return Resolution(
                status="unavailable",
                kind="app",
                source="unknown",
                question="Your PC is offline, so I can't see which app you mean.",
            )
        candidates = list(dict.fromkeys(([active] if active else []) + apps))
        if len(candidates) == 1 or (not vague_window and active):
            target = candidates[0] if len(candidates) == 1 else active
            return Resolution(
                status="resolved",
                kind="app",
                value=target,
                candidates=candidates,
                source="live_state",
                resolved_text=f"{verb} {target}",
            )
        if len(candidates) > 1:
            return Resolution(
                status="ambiguous",
                kind="app",
                candidates=candidates[:5],
                source="live_state",
                missing=["application"],
                question=f"Which window should I {verb}: "
                + ", ".join(candidates[:4])
                + ("?" if len(candidates) <= 4 else ", or another app?"),
                template=verb + " {app}",
            )
        return Resolution(
            status="unresolved",
            kind="app",
            source="unknown",
            missing=["application"],
            question=f"Which app should I {verb}?",
            template=verb + " {app}",
        )

    m = FILE_PRONOUN.match(t)
    if m:
        verb = m.group("verb").lower()
        rest = (m.group("rest") or "").strip()
        if verb == "send" and re.fullmatch(r"it|this|that", m.group("ref"), re.I):
            return Resolution()  # "send this to my manager" is about a message, not a file: the e-mail rules read it
        folder_ref = "folder" in m.group("ref").lower()
        pool = [
            p
            for p in ctx.recent_paths
            if (("." not in p.rsplit("\\", 1)[-1]) if folder_ref else ("." in p.rsplit("\\", 1)[-1]))
        ]
        last_file = str(ctx.state.get("last_file") or "")
        if not folder_ref and last_file and last_file not in pool:
            pool.insert(0, last_file)
        if folder_ref and ctx.state.get("last_folder") and ctx.state["last_folder"] not in pool:
            pool.insert(0, str(ctx.state["last_folder"]))
        # the newest task's own path wins: "it" is what was just talked about
        newest = pool[:1]
        kind_word = "folder" if folder_ref else "file"
        if len(pool) == 0:
            return (
                Resolution()
            )  # no evidence of my own: the file manager's own selection (if any) is for its handler to use
        distinct_recent = list(dict.fromkeys(pool))[:4]
        destructive = verb in (
            "delete",
            "remove",
            "rename",
            "move",
        )  # a wrong guess here costs something: several candidates -> ask
        if len(distinct_recent) == 1:
            target = distinct_recent[0]
        elif not destructive and newest:
            target = newest[0]  # "open it" / "send it": what was just talked about
        else:
            return Resolution(
                status="ambiguous",
                kind="file",
                candidates=distinct_recent,
                source="conversation",
                missing=[kind_word],
                question=f"Which {kind_word} do you mean?",
                template=f"{verb} {{file}}" + (f" {rest}" if rest else ""),
            )
        if rest and PROJECT_FOLDER.search(rest):
            ws = ctx.workspace
            if not ws:
                return Resolution(
                    status="unresolved",
                    kind="file",
                    value=target,
                    source="unknown",
                    missing=["destination folder"],
                    question="Which folder is your project folder? Give me its full path.",
                    template=f"{verb} {_quote(target)} to {{file}}",
                )
            rest = re.sub(r"(?i)\b(to|into|in)\b\s+" + PROJECT_FOLDER.pattern, lambda mm: f"to {_quote(ws)}", rest)
        resolved = f"{verb} {_quote(target)}" + (f" {rest}" if rest else "")
        return Resolution(
            status="resolved",
            kind="file",
            value=target,
            candidates=[target],
            source="conversation",
            resolved_text=resolved,
        )

    # "<verb> <anything> to the project folder" with a named file: only the destination is a reference
    m2 = re.match(
        r"^\s*(?:please\s+)?(move|copy)\s+(.+?)\s+(?:to|into|in)\s+(" + PROJECT_FOLDER.pattern + r")\s*$", t, re.I
    )
    if m2:
        ws = ctx.workspace
        if ws:
            return Resolution(
                status="resolved",
                kind="file",
                value=ws,
                source="live_state",
                resolved_text=f"{m2.group(1)} {m2.group(2)} to {_quote(ws)}",
            )
        return Resolution(
            status="unresolved",
            kind="file",
            source="unknown",
            missing=["destination folder"],
            question="Which folder is your project folder? Give me its full path.",
            template=f"{m2.group(1)} {m2.group(2)} to {{file}}",
        )

    return Resolution()
