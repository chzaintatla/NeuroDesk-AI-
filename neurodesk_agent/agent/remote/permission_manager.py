"""The consent of the person at the PC.

The agent shows the question itself and there is deliberately no API that answers it: a stolen account, a compromised server
or another program calling the agent can ask, but only a click on this PC says yes. No answer means no. A code shown both on
the phone and in the question ties the question to the phone in the user's hand."""
import json
import os
import re
import time
from pathlib import Path
from typing import Callable, Optional

from agent.remote import trusted_phones
from agent.remote.platform_adapter import PlatformAdapter

APPROVAL_SECONDS = 60
MAX_LOG_BYTES = 2_000_000


def one_line(value, limit: int = 80) -> str:
    """Text from the network, made safe to put in the question: it cannot add lines of its own."""
    return re.sub(r"[\x00-\x1f\x7f  ‪-‮⁦-⁩]+", " ", str(value or "")).strip()[:limit]


class PermissionManager:
    def __init__(self, adapter: PlatformAdapter, session_id: str):
        self._os = adapter
        self._title = f"NeuroDesk remote access {session_id[-6:]}"
        self._trust_title = f"NeuroDesk trusted phone {session_id[-6:]}"
        self._hide: Optional[Callable[[], None]] = None
        self.trusted_phone = False  # this session started without a question because the person at the PC trusted this phone

    def request_approval(self, requester: str, code: str, phone_id: str = "") -> bool:
        if phone_id and trusted_phones.is_trusted(requester, phone_id):
            self.trusted_phone = True
            return True
        text = ("A phone is asking to SEE and CONTROL this whole PC.\n\n"
                f"Account:  {one_line(requester) or 'unknown'}\n"
                f"Code:  {one_line(code, 12)}\n\n"
                "Choose Yes only if you started this and the phone shows the same code.\n\n"
                "A banner stays on screen while it runs; click it to end remote access.")
        return self._os.ask(self._title, text, APPROVAL_SECONDS) is True

    def offer_trust(self, requester: str, phone_id: str) -> bool:
        """After a Yes: may this phone start next time without the question? Only a Yes on this PC says so."""
        if not trusted_phones.valid(phone_id):
            return False
        text = (f"Remote access for {one_line(requester) or 'this account'} is on.\n\n"
                "Trust this phone?\n"
                "Yes: next time this phone connects without asking. The banner still shows and you can end it at any time.\n"
                "No: ask every time.\n\n"
                "You can remove trusted phones in NeuroDesk > Settings > Permissions. A trusted phone that is not used for 30 days is asked about again.")
        if self._os.ask(self._trust_title, text, APPROVAL_SECONDS) is True:
            return trusted_phones.trust(requester, phone_id)
        return False

    def cancel_question(self) -> None:
        self._os.dismiss_question(self._title)
        self._os.dismiss_question(self._trust_title)

    def show_banner(self, requester: str, on_stop: Callable[[], None], on_lost: Callable[[], None]) -> None:
        who = one_line(requester, 36)
        self._hide = self._os.show_indicator(f"NeuroDesk: remote access is ON ({who}).  Click here to end it.", on_stop, on_lost)

    def hide_banner(self) -> None:
        hide, self._hide = self._hide, None
        if hide:
            hide()


def audit(session_id: str, action: str, detail: str = "") -> None:
    """The PC's own record (%LOCALAPPDATA%\\NeuroDesk\\logs\\remote-audit.log). Never what was typed, and never pictures."""
    try:
        folder = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "logs"
        folder.mkdir(parents=True, exist_ok=True)
        path = folder / "remote-audit.log"
        if path.exists() and path.stat().st_size > MAX_LOG_BYTES:
            os.replace(path, folder / "remote-audit.log.1")
        with path.open("a", encoding="utf-8") as f:
            f.write(json.dumps({"at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "session": session_id, "action": action,
                                "detail": one_line(detail, 200)}) + "\n")
    except OSError:
        pass  # a full disk must not break ending a session
