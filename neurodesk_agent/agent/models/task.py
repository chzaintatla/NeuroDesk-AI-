from pydantic import BaseModel
from typing import Optional, Any, List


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


class PlanStep(BaseModel):
    """One step of a multi-step plan, matching the shape produced by the
    backend's AI Brain (app.agents.langchain_agent.select_tools)."""
    tool: str = "general"
    action: str = "execute"
    target: str = ""
    params: Optional[dict] = None
    powershell_command: Optional[str] = None
    requires_confirmation: bool = False
    category: Optional[str] = None
    risk_level: Optional[str] = None


class StepResult(BaseModel):
    index: int
    tool: str
    action: str
    target: str
    status: str        # success | error
    output: Any = ""
    exit_code: int = 0
    error: Optional[str] = None
    recovered: bool = False   # true if an initial failure was reconciled as benign


class PlanRequest(BaseModel):
    """A full multi-step task: run every step in order, stop on the first
    unrecoverable failure (unless stop_on_error is False), and optionally push
    per-step progress back to the backend as each step finishes."""
    steps: List[PlanStep]
    command_id: Optional[int] = None
    device_id: Optional[int] = None
    report_url: Optional[str] = None
    stop_on_error: bool = True
    async_exec: bool = False


class PlanResult(BaseModel):
    command_id: Optional[int] = None
    status: str    # completed | partial | failed
    steps: List[StepResult]
    completed_steps: int
    total_steps: int
