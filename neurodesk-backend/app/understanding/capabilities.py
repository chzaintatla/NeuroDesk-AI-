"""CapabilityKnowledgeService: what NeuroDesk can actually do, generated from the Tool Registry so the documentation
cannot drift from the code. Every record carries a version (a hash of the registry entry); a record whose capability
left the registry is never trusted, and the DB copy (capability_documents) is refreshed from here.
"""

import hashlib
import json
from datetime import datetime
from typing import Dict, List, Optional

from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.tools import registry

_DOMAINS = (
    ("app.", "application_control"),
    ("window.", "application_control"),
    ("vscode.", "application_control"),
    ("claude.", "application_control"),
    ("browser.", "browser_automation"),
    ("email.", "communication"),
    ("file.", "file_management"),
    ("folder.", "file_management"),
    ("archive.", "file_management"),
    ("terminal.", "terminal"),
    ("project.", "terminal"),
    ("software.", "terminal"),
    ("windows_service.", "terminal"),
    ("system.get_installed", "terminal"),
    ("system.", "device_management"),
    ("screenshot.", "screen"),
    ("clipboard.", "screen"),
    ("media.", "media"),
)

_ENVIRONMENT = {"browser_automation": "browser_extension", "communication": "browser_extension"}

# What cannot be promised, per tool or per domain. Honest limits are retrieved too, so an answer never overreaches.
_LIMITS = {
    "file.delete": ["Moves to the Recycle Bin; never deletes drive roots or Windows / Program Files folders."],
    "file.move": ["Never overwrites an existing file."],
    "file.copy": ["Never overwrites an existing file."],
    "file.search": ["Searches names only, never file contents."],
    "system.shutdown": ["Needs an online PC; the PC cannot be switched on again by NeuroDesk (no Wake-on-LAN)."],
    "system.restart": ["Unsaved work in open apps can be lost."],
    "system.sleep": ["The PC stops responding until it is woken at the machine."],
    "system.lock": ["A locked session cannot run tasks that need the screen until it is unlocked."],
    "app.close": ["Closes politely; the app may ask to save first."],
    "terminal.execute": ["Only for a command the user asked for in so many words; always needs approval."],
    "email.send": ["Always asks for confirmation; works through a Gmail account open in the browser."],
    "browser.close_tab": ["Never closes the window: if it is the last tab, a new tab is opened first."],
}
_DOMAIN_LIMITS = {
    "browser_automation": ["Needs the NeuroDesk browser extension connected in the chosen browser profile."],
    "file_management": ["Works on the paired PC's own drives only, after the agent checks every path again."],
    "application_control": ["Needs an unlocked Windows session for anything that shows a window."],
}
_VERIFY = {
    "application_control": "The agent checks that the app's window appears (or is gone) after the action.",
    "browser_automation": "The extension reports the tab / window state after the action.",
    "file_management": "The agent re-reads the path after the action and reports what changed.",
    "terminal": "The real exit code and output of the command are returned.",
    "device_management": "The agent reports that the command was accepted; the PC state is re-read afterwards.",
    "communication": "Gmail's own confirmation in the browser tab.",
    "screen": "The captured image is returned to the chat.",
    "media": "The key press is reported; the media state itself is not read back.",
}


class CapabilityRecord(BaseModel):
    capability_id: str
    name: str
    description: str
    operation: str
    domain: str
    required_inputs: List[str] = Field(default_factory=list)
    input_schema: Dict[str, dict] = Field(default_factory=dict)
    preconditions: List[str] = Field(default_factory=list)
    required_permissions: str = "safe"
    execution_environment: str = "windows_agent"
    availability_requirements: List[str] = Field(default_factory=list)
    known_limitations: List[str] = Field(default_factory=list)
    verification_method: str = ""
    doc_version: str = ""
    keywords: List[str] = Field(default_factory=list)

    def text(self) -> str:
        """The searchable document for this capability."""
        parts = [self.name, self.description, self.domain.replace("_", " "), " ".join(self.keywords)]
        parts += [f"{k}: {v.get('description', '')}" for k, v in self.input_schema.items()]
        parts += self.known_limitations
        return ". ".join(p for p in parts if p)


def domain_of(tool_name: str) -> str:
    for prefix, domain in _DOMAINS:
        if tool_name.startswith(prefix):
            return domain
    return "general"


def _record(tool: registry.Tool) -> CapabilityRecord:
    domain = domain_of(tool.name)
    schema = {k: {"description": v.lstrip("*"), "required": v.startswith("*")} for k, v in tool.params.items() if v}
    env = _ENVIRONMENT.get(domain, "windows_agent")
    pre = ["The paired PC is online with the NeuroDesk agent running"]
    if tool.needs_browser or domain == "browser_automation":
        pre.append("A browser profile with the NeuroDesk extension is chosen")
    if tool.risk in ("dangerous", "critical"):
        pre.append("The user approves the exact action first")
    elif tool.risk == "sensitive":
        pre.append("Allowed by the user's permission settings for this kind of action")
    availability = ["Windows PC with the agent connected"] + (
        ["Browser extension connected"] if env == "browser_extension" else []
    )
    digest = hashlib.sha1(
        json.dumps([tool.name, tool.description, sorted(tool.params.items()), tool.risk]).encode(),
        usedforsecurity=False,
    ).hexdigest()[:10]
    keywords = sorted(
        set(tool.name.replace(".", " ").replace("_", " ").split())
        | {w.lower() for e in tool.examples for w in e.split()}
    )
    return CapabilityRecord(
        capability_id=tool.name,
        name=tool.name.replace(".", " ").replace("_", " "),
        description=tool.description,
        operation=tool.name.split(".", 1)[-1],
        domain=domain,
        required_inputs=tool.required(),
        input_schema=schema,
        preconditions=pre,
        required_permissions=tool.risk,
        execution_environment=env,
        availability_requirements=availability,
        known_limitations=_LIMITS.get(tool.name, []) + _DOMAIN_LIMITS.get(domain, []),
        verification_method=_VERIFY.get(domain, ""),
        doc_version=digest,
        keywords=keywords,
    )


def all_records() -> List[CapabilityRecord]:
    return [_record(t) for t in registry._T]


def get_record(capability_id: str) -> Optional[CapabilityRecord]:
    tool = registry.get(capability_id)
    return _record(tool) if tool else None


def registry_version() -> str:
    return hashlib.sha1(
        "".join(sorted(r.doc_version for r in all_records())).encode(), usedforsecurity=False
    ).hexdigest()[:10]


def exists(capability_id: str) -> bool:
    return registry.get(capability_id) is not None


def domains_summary() -> Dict[str, List[str]]:
    out: Dict[str, List[str]] = {}
    for r in all_records():
        out.setdefault(r.domain, []).append(r.capability_id)
    return out


def sync_to_db(db: Session) -> dict:
    """Brings capability_documents in line with the registry: new and changed tools are written, tools that left it are
    marked inactive. Returns counts, so a caller (or a test) can see what moved."""
    from app.database.models import CapabilityDocument

    now = datetime.utcnow()
    records = {r.capability_id: r for r in all_records()}
    rows = {r.capability_id: r for r in db.query(CapabilityDocument).all()}
    added = updated = retired = 0
    for cid, rec in records.items():
        row = rows.get(cid)
        if row is None:
            db.add(
                CapabilityDocument(
                    capability_id=cid,
                    title=rec.name,
                    content=rec.text(),
                    meta=rec.model_dump_json(),
                    version=rec.doc_version,
                    is_active=True,
                    updated_at=now,
                )
            )
            added += 1
        elif row.version != rec.doc_version or not row.is_active:
            row.title, row.content, row.meta = rec.name, rec.text(), rec.model_dump_json()
            row.version, row.is_active, row.updated_at = rec.doc_version, True, now
            updated += 1
    for cid, row in rows.items():
        if cid not in records and row.is_active:
            row.is_active, row.updated_at = False, now
            retired += 1
    db.commit()
    return {"added": added, "updated": updated, "retired": retired, "total": len(records)}
