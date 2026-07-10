from pydantic import BaseModel
from typing import Optional, Any


class TaskRequest(BaseModel):
    tool: str           # file | browser | email | application | system | powershell | general
    action: str         # open, close, install, search, send, run, etc.
    target: str = ""    # app name, file path, URL, etc.
    params: Optional[dict] = None   # extra params (e.g. form data, email body)
    powershell_command: Optional[str] = None  # direct PS command override


class TaskResult(BaseModel):
    status: str        # success | error
    output: Any = ""
    exit_code: int = 0
    error: Optional[str] = None


class CommandRequest(BaseModel):
    """Raw powershell/cmd execution request from the desktop app."""
    type: str = "powershell"   # powershell | cmd
    command: str = ""
