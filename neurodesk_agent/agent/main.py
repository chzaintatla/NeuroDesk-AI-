"""
NeuroDesk AI — Python Automation Agent
Runs as a FastAPI server on http://localhost:8002
Receives task requests from the Flutter Desktop app or backend.
"""
import json
import subprocess
from datetime import datetime
import requests
from starlette.concurrency import run_in_threadpool
from fastapi import FastAPI, HTTPException, BackgroundTasks
from pydantic import BaseModel
from typing import Optional, List

from agent.models.task import TaskRequest, TaskResult, CommandRequest, PlanStep, PlanRequest, PlanResult, StepResult
from agent.services.execution_service import execute, execute_plan
from agent.services import memory_service, stop_control
from agent.local_only import LocalOnlyMiddleware

app = FastAPI(title="NeuroDesk Agent", version="1.0.0")

# No CORS: no web page may call the agent (see agent/local_only.py).
app.add_middleware(LocalOnlyMiddleware)

# ─── Running task tracker ────────────────────────────────────────────────────
_running_tasks: dict = {}   # task_id -> {status, result, started_at}
_running_plans: dict = {}   # plan_id -> {status, steps, command_id, started_at}
_task_counter = 0
_plan_counter = 0


def _next_id() -> int:
    global _task_counter
    _task_counter += 1
    return _task_counter


def _next_plan_id() -> int:
    global _plan_counter
    _plan_counter += 1
    return _plan_counter


# ─── Endpoints ───────────────────────────────────────────────────────────────

@app.get("/")
def home():
    return {"message": "NeuroDesk Agent Running", "version": "1.0.0"}


@app.get("/status")
def get_status():
    import os
    import time
    import psutil
    mem = psutil.virtual_memory()
    disk = psutil.disk_usage(os.environ.get("SystemDrive", "C:") + "\\")
    return {
        "status": "online",
        "cpu_percent": psutil.cpu_percent(interval=0.2),
        "memory_percent": mem.percent,
        "memory_used_gb": round(mem.used / 1024 ** 3, 1),
        "memory_total_gb": round(mem.total / 1024 ** 3, 1),
        "disk_percent": disk.percent,
        "disk_free_gb": round(disk.free / 1024 ** 3, 1),
        "uptime_hours": round((time.time() - psutil.boot_time()) / 3600, 1),
        "running_tasks": sum(1 for t in _running_tasks.values() if t["status"] == "running"),
        "total_tasks": len(_running_tasks),
    }


class ExecuteRequest(BaseModel):
    tool: str = "powershell"
    action: str = "execute"
    target: str = ""
    params: Optional[dict] = None
    powershell_command: Optional[str] = None
    async_exec: bool = False   # if True, returns task_id immediately


@app.post("/execute")
def execute_task(req: ExecuteRequest, background_tasks: BackgroundTasks):
    task_id = _next_id()
    task = TaskRequest(
        tool=req.tool,
        action=req.action,
        target=req.target,
        params=req.params,
        powershell_command=req.powershell_command,
    )

    if req.async_exec:
        _running_tasks[task_id] = {
            "status": "running",
            "result": None,
            "started_at": datetime.utcnow().isoformat(),
        }
        background_tasks.add_task(_run_task_bg, task_id, task)
        return {"task_id": task_id, "status": "running"}

    # Synchronous execution
    result = execute(task)
    memory_service.record_command(
        req.target or req.powershell_command or req.tool,
        result.status,
        str(result.output)[:300],
    )
    return result


def _run_task_bg(task_id: int, task: TaskRequest):
    try:
        result = execute(task)
        _running_tasks[task_id] = {
            "status": result.status,
            "result": result.dict(),
            "completed_at": datetime.utcnow().isoformat(),
        }
        memory_service.record_command(task.target or task.tool, result.status, str(result.output)[:300])
    except Exception as e:
        _running_tasks[task_id] = {
            "status": "error",
            "result": {"error": str(e)},
            "completed_at": datetime.utcnow().isoformat(),
        }


@app.get("/tasks/{task_id}")
def get_task_status(task_id: int):
    task = _running_tasks.get(task_id)
    if not task:
        raise HTTPException(status_code=404, detail="Task not found")
    return {"task_id": task_id, **task}


@app.get("/tasks")
def list_tasks():
    return [{"task_id": tid, **info} for tid, info in _running_tasks.items()]


# ─── Multi-step plan execution ───────────────────────────────────────────────

def _report_progress(report_url: Optional[str], command_id: Optional[int], device_id: Optional[int],
                      status: str, step_result: Optional[StepResult] = None):
    """Best-effort push of progress to whoever asked for it (e.g. the desktop
    app or backend). Never raises — a dead webhook must not abort the plan."""
    if not report_url:
        return
    payload = {
        "command_id": command_id,
        "device_id": device_id,
        "status": status,
        "step": step_result.dict() if step_result else None,
    }
    try:
        requests.post(report_url, json=payload, timeout=5)
    except Exception:
        pass


def _run_plan_bg(plan_id: int, req: PlanRequest):
    def on_step(step_result: StepResult):
        _running_plans[plan_id]["steps"].append(step_result.dict())
        _report_progress(req.report_url, req.command_id, req.device_id, "running", step_result)

    try:
        result = execute_plan(req.steps, stop_on_error=req.stop_on_error, on_step_complete=on_step)
        _running_plans[plan_id].update({
            "status": result.status,
            "completed_steps": result.completed_steps,
            "total_steps": result.total_steps,
            "completed_at": datetime.utcnow().isoformat(),
        })
        _report_progress(req.report_url, req.command_id, req.device_id, result.status)
        summary = " | ".join(f"[{s.index}] {s.tool}.{s.action}: {s.status}" for s in result.steps)
        memory_service.record_command(
            f"plan({len(req.steps)} steps)", result.status, summary[:300],
        )
    except Exception as e:
        _running_plans[plan_id].update({"status": "error", "error": str(e),
                                         "completed_at": datetime.utcnow().isoformat()})
        _report_progress(req.report_url, req.command_id, req.device_id, "error")


@app.post("/plan/execute")
def plan_execute(req: PlanRequest, background_tasks: BackgroundTasks):
    """Execute a full multi-step plan (the `step_details` array produced by the
    backend's AI Brain) in order, reporting progress after every step."""
    if not req.steps:
        raise HTTPException(status_code=400, detail="Plan has no steps")

    plan_id = _next_plan_id()
    _running_plans[plan_id] = {
        "status": "running",
        "command_id": req.command_id,
        "device_id": req.device_id,
        "steps": [],
        "total_steps": len(req.steps),
        "started_at": datetime.utcnow().isoformat(),
    }

    if req.async_exec:
        background_tasks.add_task(_run_plan_bg, plan_id, req)
        return {"plan_id": plan_id, "status": "running", "total_steps": len(req.steps)}

    def on_step(step_result: StepResult):
        _running_plans[plan_id]["steps"].append(step_result.dict())
        _report_progress(req.report_url, req.command_id, req.device_id, "running", step_result)

    result = execute_plan(req.steps, stop_on_error=req.stop_on_error, on_step_complete=on_step)
    _running_plans[plan_id].update({
        "status": result.status,
        "completed_steps": result.completed_steps,
        "total_steps": result.total_steps,
        "completed_at": datetime.utcnow().isoformat(),
    })
    memory_service.record_command(
        f"plan({len(req.steps)} steps)", result.status,
        " | ".join(f"[{s.index}] {s.tool}.{s.action}: {s.status}" for s in result.steps)[:300],
    )
    return PlanResult(command_id=req.command_id, **result.dict(exclude={"command_id"}))


@app.get("/plans/{plan_id}")
def get_plan_status(plan_id: int):
    plan = _running_plans.get(plan_id)
    if not plan:
        raise HTTPException(status_code=404, detail="Plan not found")
    return {"plan_id": plan_id, **plan}


@app.get("/plans")
def list_plans():
    return [{"plan_id": pid, **info} for pid, info in _running_plans.items()]


# ─── Tool-specific convenience endpoints ─────────────────────────────────────

@app.post("/file/search")
def file_search(name: str, root: Optional[str] = None):
    from agent.tools.file_tool import search_file
    return search_file(name, root)


@app.post("/file/list")
def file_list(path: Optional[str] = None):
    from agent.tools.file_tool import list_directory
    return list_directory(path)


@app.post("/app/open")
def app_open(name: str):
    from agent.tools.application_tool import open_app
    return open_app(name)


@app.post("/app/close")
def app_close(name: str):
    from agent.tools.application_tool import close_app
    return close_app(name)


@app.post("/app/install")
def app_install(name: str):
    from agent.tools.application_tool import install_app
    return install_app(name)


@app.post("/browser/open")
def browser_open(url: str):
    from agent.tools.browser_tool import open_website
    return open_website(url)


@app.post("/browser/search")
def browser_search(query: str):
    from agent.tools.browser_tool import google_search
    return google_search(query)


@app.get("/system/info")
def system_info():
    from agent.tools.system_tool import get_system_info
    return get_system_info()


@app.post("/agent/stop")
def agent_stop():
    """Emergency Stop: refuse new work and kill whatever's currently running
    (see agent/services/stop_control.py). Called by the desktop app, either
    directly (local stop button) or relayed from the backend's agent.stop
    WebSocket message (mobile-triggered stop)."""
    stop_control.request_stop()
    return {"status": "stopped"}


@app.post("/agent/resume")
def agent_resume():
    stop_control.resume()
    return {"status": "resumed"}


@app.get("/agent/stop-status")
def agent_stop_status():
    return {"stopped": stop_control.is_stopped()}


@app.get("/system/discover")
def system_discover():
    """Full inventory snapshot (OS/hardware/terminals/installed apps) for the
    desktop app to relay to the backend's system_inventory table."""
    from agent.tools.system_tool import run_discovery
    return run_discovery()


@app.post("/system/run")
def system_run(command: str, shell: str = "powershell"):
    from agent.tools.system_tool import execute_command
    return execute_command(command, shell)


@app.post("/system/shutdown")
def system_shutdown(delay: int = 5):
    from agent.tools.system_tool import shutdown
    return shutdown(delay)


@app.post("/system/restart")
def system_restart(delay: int = 5):
    from agent.tools.system_tool import restart
    return restart(delay)


# ─── Memory / habits ─────────────────────────────────────────────────────────

@app.get("/memory/recent")
def memory_recent(limit: int = 10):
    return memory_service.get_recent(limit)


@app.get("/memory/habits")
def memory_habits(n: int = 5):
    return memory_service.get_top_habits(n)


# ─── Schedule (simple cron via Windows Task Scheduler) ───────────────────────

class ScheduleRequest(BaseModel):
    name: str
    command: str
    cron: str = "daily"   # daily | hourly | onetime
    time: str = "08:00"


@app.post("/schedule")
def schedule_task(req: ScheduleRequest):
    try:
        ps = f"""
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-Command `"{req.command}`""
$trigger = New-ScheduledTaskTrigger -{req.cron.capitalize()} -At "{req.time}"
Register-ScheduledTask -TaskName "{req.name}" -Action $action -Trigger $trigger -Force
"""
        result = subprocess.run(["powershell", "-Command", ps], capture_output=True, text=True)
        return {
            "status": "success" if result.returncode == 0 else "error",
            "output": result.stdout,
            "error": result.stderr,
        }
    except Exception as e:
        return {"status": "error", "error": str(e)}


# ─── Browser email (the NeuroDesk extension in Chrome / Edge profiles) ───────────────────────────
from fastapi import WebSocket, WebSocketDisconnect  # noqa: E402
from agent.services.mail_bridge import bridge, origin_allowed, pair_code  # noqa: E402

_MAIL_OPS = {"list_gmail_tabs", "search", "thread", "reply"}


@app.websocket("/ext")
async def extension_socket(ws: WebSocket):
    """The extension's connection. Refused unless it comes from an extension (not a web page), to the loopback
    address, with the pairing code shown in the desktop app. The first message is a hello describing the profile."""
    host = (ws.headers.get("host") or "").rsplit(":", 1)[0].lower()
    if host not in ("127.0.0.1", "localhost") or not origin_allowed(ws.headers.get("origin")):
        await ws.close(code=1008)
        return
    await ws.accept()
    try:
        hello = json.loads(await ws.receive_text())
    except (ValueError, WebSocketDisconnect):
        await ws.close(code=1008)
        return
    if not isinstance(hello, dict) or hello.get("type") != "hello" or hello.get("pair_code") != pair_code():
        await ws.send_text(json.dumps({"type": "pair_failed", "error": "Wrong pairing code. Copy it from the NeuroDesk desktop app."}))
        await ws.close(code=1008)
        return
    conn = await bridge.attach(ws, hello)
    await ws.send_text(json.dumps({"type": "paired", "install_id": conn.install_id}))
    try:
        while True:
            bridge.on_message(conn, await ws.receive_text())
    except WebSocketDisconnect:
        pass
    finally:
        bridge.detach(conn)


@app.get("/mail/pair-code")
def mail_pair_code(renew: bool = False):
    return {"code": pair_code(renew)}


@app.get("/mail/sessions")
async def mail_sessions():
    """Connected profiles and their open Gmail tabs (for the setup screen and for discovery)."""
    return await bridge.discover()


class MailRequest(BaseModel):
    op: str
    install_id: Optional[str] = None
    args: dict = {}


@app.post("/mail/request")
async def mail_request(req: MailRequest):
    if req.op == "discover":
        return await bridge.discover()
    if req.op not in _MAIL_OPS or not req.install_id:
        raise HTTPException(status_code=400, detail="Unknown mail operation")
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    return await bridge.request(req.install_id, req.op, req.args)


# ─── AI coding apps (Antigravity, Claude, Claude Code) ───────────────────────────────────────────
import sys as _sys  # noqa: E402
import threading as _threading  # noqa: E402
import time as _time  # noqa: E402
import uuid as _uuid  # noqa: E402
from agent.tools import dev_apps  # noqa: E402

_dev_runs: dict = {}  # run_id -> {backend, token, command_id}
_DEV_OPS = {"detect", "open_app", "open_folder", "find_folders", "prompt", "changes"}


class DevRequest(BaseModel):
    op: str
    app: Optional[str] = None
    folder: Optional[str] = None
    name: Optional[str] = None
    prompt: Optional[str] = None
    since: Optional[float] = None
    resume: Optional[str] = None
    command_id: Optional[int] = None
    backend_url: Optional[str] = None  # where to report progress and ask for approvals (the desktop app passes these)
    token: Optional[str] = None


def _backend(run: dict, method: str, path: str, body: Optional[dict] = None, timeout: int = 15):
    if not run.get("backend") or not run.get("token") or not run.get("command_id"):
        return None
    try:
        return requests.request(method, f"{run['backend']}{path}", json=body, timeout=timeout,
                                headers={"Authorization": f"Bearer {run['token']}"})
    except requests.RequestException:
        return None


def _mcp_command() -> list:
    if getattr(_sys, "frozen", False):  # the installed agent: the same executable runs the MCP server
        return [_sys.executable, "--mcp-approve"]
    return [_sys.executable, "-m", "agent.mcp_approve"]


@app.post("/dev/run")
def dev_run(req: DevRequest):
    """One step with an AI coding app. Long for `prompt` with Claude Code (it waits for the result)."""
    if req.op not in _DEV_OPS:
        raise HTTPException(status_code=400, detail="Unknown operation")
    if stop_control.is_stopped() and req.op in ("open_app", "open_folder", "prompt"):
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    if req.op == "detect":
        return {"ok": True, "apps": dev_apps.detect()}
    if req.op == "open_app":
        return dev_apps.open_app(req.app or "")
    if req.op == "open_folder":
        return dev_apps.open_folder(req.app or "", req.folder or "")
    if req.op == "find_folders":
        return {"ok": True, "folders": dev_apps.find_folders(req.name or "")}
    if req.op == "changes":
        return dev_apps.project_changes(req.folder or "", req.since or 0, req.app)
    if not (req.prompt or "").strip():
        return {"ok": False, "code": "error", "error": "The prompt is empty."}
    if req.app == "antigravity":
        return dev_apps.antigravity_prompt(req.folder or "", req.prompt)
    if req.app in ("claude_code", "claude_desktop"):
        run_id = _uuid.uuid4().hex
        run = {"backend": (req.backend_url or "").rstrip("/"), "token": req.token, "command_id": req.command_id}
        _dev_runs[run_id] = run

        def progress(text: str):
            _backend(run, "POST", f"/commands/{run['command_id']}/progress", {"text": text[:300]}, timeout=5)

        try:
            return dev_apps.claude_code_run(req.folder or "", req.prompt, run_id, req.resume, progress, _mcp_command())
        finally:
            _dev_runs.pop(run_id, None)
    return {"ok": False, "code": "unsupported", "error": "That app cannot take prompts from NeuroDesk."}


class ApprovalAsk(BaseModel):
    run_id: str
    tool_name: str
    input: dict = {}


@app.post("/dev/approval")
def dev_approval(ask: ApprovalAsk):
    """Claude Code wants to use a tool that needs permission: ask the user through the server and wait (up to
    15 minutes, the server's limit). No answer, an error, or an unknown run all mean deny."""
    run = _dev_runs.get(ask.run_id)
    if run is None:
        return {"allow": False, "message": "This run is not known to NeuroDesk."}
    detail = json.dumps(ask.input)[:600]
    r = _backend(run, "POST", f"/commands/{run['command_id']}/external-permission",
                 {"app": "Claude Code", "action": ask.tool_name[:80], "detail": detail})
    if r is None or r.status_code != 200:
        return {"allow": False, "message": "The approval request could not reach the user."}
    request_id = r.json().get("request_id")
    end = _time.time() + 16 * 60
    while _time.time() < end:
        if stop_control.is_stopped():
            return {"allow": False, "message": "Emergency Stop is on."}
        s = _backend(run, "GET", f"/permissions/requests/{request_id}")
        if s is not None and s.status_code == 200:
            status = s.json().get("status")
            if status in ("allowed_once", "allowed_session", "always_allowed"):
                return {"allow": True}
            if status in ("denied", "expired"):
                return {"allow": False, "message": f"The user {'denied' if status == 'denied' else 'did not answer'} this."}
        _time.sleep(2)
    return {"allow": False, "message": "No answer in time."}


# ─── File manager (agent/services/file_manager.py) ───────────────────────────────────────────────
from agent.services import file_manager as _fm  # noqa: E402

_FILE_OPS = {
    "list_drives": lambda a, ctx: _fm.list_drives(),
    "list_directory": lambda a, ctx: _fm.list_directory(a.get("path", ""), a.get("sort", "name"), bool(a.get("descending")), False, a.get("query", "")),
    "details": lambda a, ctx: _fm.details(a.get("path", ""), bool(a.get("folder_size"))),
    "search": lambda a, ctx: _fm.search(a.get("root", ""), a.get("name", ""), a.get("ext", ""), a.get("modified", ""),
                                        int(a.get("max", 100)), cancelled=stop_control.is_stopped),
    "search_folders": lambda a, ctx: _fm.search_folders(a.get("root", ""), a.get("name", ""), int(a.get("max", 30)), stop_control.is_stopped),
    "create_folder": lambda a, ctx: _fm.create_folder(a.get("parent", ""), a.get("name", "")),
    "copy": lambda a, ctx: _fm.copy(a.get("source", ""), a.get("destination", "")),
    "move": lambda a, ctx: _fm.move(a.get("source", ""), a.get("destination", "")),
    "rename": lambda a, ctx: _fm.rename(a.get("path", ""), a.get("name", "")),
    "delete": lambda a, ctx: _fm.delete(a.get("path", "")),
    "open": lambda a, ctx: _fm.open_path(a.get("path", "")),
    "zip": lambda a, ctx: _fm.zip_folder(a.get("path", ""), a.get("destination"), a.get("name"), ctx["progress"], stop_control.is_stopped),
    "verify_zip": lambda a, ctx: _fm.verify_zip(a.get("path", "")),
    "extract": lambda a, ctx: _fm.extract_zip(a.get("path", ""), a.get("destination")),
}


class FileOpRequest(BaseModel):
    op: str
    args: dict = {}
    command_id: Optional[int] = None
    backend_url: Optional[str] = None  # for "send" (upload) and progress reports; passed by the desktop app
    token: Optional[str] = None


@app.post("/files/op")
def files_op(req: FileOpRequest):
    """One file operation. "send" = upload a file (or a freshly made ZIP of a folder) for the chat."""
    run = {"backend": (req.backend_url or "").rstrip("/"), "token": req.token, "command_id": req.command_id}

    def progress(text: str):
        _backend(run, "POST", f"/commands/{req.command_id}/progress", {"text": text[:300]}, timeout=5)

    if stop_control.is_stopped() and req.op not in ("list_drives", "list_directory", "details", "verify_zip"):
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    try:
        if req.op == "send":
            if not run["backend"] or not run["token"]:
                return {"ok": False, "code": "error", "error": "Sending needs the desktop app to be signed in."}
            path = req.args.get("path", "")
            made = None
            if _fm.resolve(path).is_dir():
                progress("Making a ZIP of the folder…")
                made = _fm.zip_folder(path, None, req.args.get("name"), progress, stop_control.is_stopped)
                path = made["zip"]
            progress("Uploading…")
            sent = _fm.upload(path, run["backend"], run["token"], req.command_id)
            return {"ok": True, **sent, "zip": made}
        handler = _FILE_OPS.get(req.op)
        if handler is None:
            raise HTTPException(status_code=400, detail="Unknown file operation")
        return {"ok": True, **handler(req.args or {}, {"progress": progress})}
    except _fm.FileError as exc:
        return {"ok": False, "code": exc.code, "error": exc.message}
    except PermissionError as exc:
        return {"ok": False, "code": "denied", "error": f"Windows refused access: {exc.filename or ''}".strip()}
    except OSError as exc:
        return {"ok": False, "code": "error", "error": f"{exc.strerror or 'File error'}: {exc.filename or ''}".strip()}


# ─── Browser automation (the NeuroDesk Browser Agent extension in each connected profile) ─────────
import base64 as _b64  # noqa: E402
import os  # noqa: E402
from pathlib import Path  # noqa: E402
from agent.services import browser_discovery as _bd  # noqa: E402

_BROWSER_OPS = {"state", "list_tabs", "new_tab", "close_tab", "focus_tab", "navigate", "back", "forward", "refresh", "web_search",
                "extract", "screenshot", "snapshot", "guard", "click", "type", "select", "scroll", "press_key", "extract_text",
                "extract_links", "search_page", "media",
                # tabs and windows: each a separate action (closing a tab never closes its window)
                "list_windows", "close_tabs", "duplicate_tab", "pin_tab", "unpin_tab", "restore_closed_tab",
                "get_window_state", "focus_window", "window", "close_window",
                # forms: read / fill / move between pages / submit (submit only after the user's approval, see form_service)
                "form_schema", "form_fill", "form_attach", "form_nav", "form_result", "form_pick"}


class BrowserOpRequest(BaseModel):
    op: str
    install_id: Optional[str] = None
    args: dict = {}
    command_id: Optional[int] = None
    backend_url: Optional[str] = None
    token: Optional[str] = None


class TerminalOpRequest(BaseModel):
    op: str
    args: dict = {}
    command_id: Optional[int] = None
    backend_url: Optional[str] = None
    token: Optional[str] = None


_TERMINAL_OPS = {"discover", "list", "create", "execute", "output", "cancel", "close", "input", "run_once", "elevated",
                 "sw_find", "sw_details", "sw_check", "sw_install", "sw_uninstall", "sw_validate", "svc_status", "svc_action",
                 "sw_prepare", "sw_install_verified", "sw_version", "sw_upgradable"}


@app.post("/terminal/op")
async def terminal_op(req: TerminalOpRequest):
    """Terminals (agent/services/terminal.py), software (software.py) and Windows services. Commands come only from
    a NeuroDesk task the user asked for (the server checked and, where needed, the user approved it)."""
    from agent.services import software as sw, terminal as term
    if req.op not in _TERMINAL_OPS:
        raise HTTPException(status_code=400, detail="Unknown terminal operation")
    changing = req.op in ("execute", "run_once", "elevated", "sw_install", "sw_install_verified", "sw_uninstall", "svc_action", "input", "create")
    if changing and stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    a = req.args or {}
    run = {"backend": (req.backend_url or "").rstrip("/"), "token": req.token, "command_id": req.command_id}
    last = {"t": 0.0}

    def progress(r: dict):
        # live output for the chat: the newest lines, at most every 2 seconds (the full output comes with the result)
        if _time.time() - last["t"] < 2:
            return
        last["t"] = _time.time()
        lines = [l for l in (r.get("stdout", "") + "\n" + r.get("stderr", "")).split("\n") if l.strip()][-3:]
        if lines:
            _backend(run, "POST", f"/commands/{req.command_id}/progress", {"text": " | ".join(lines)[:300]}, timeout=5)

    def call():
        k = a.get("type") or a.get("kind") or "powershell"
        if req.op == "discover":
            return term.discover()
        if req.op == "list":
            return term.list_sessions()
        if req.op == "create":
            return term.create_session(k, a.get("cwd"))
        if req.op == "execute":
            t = int(a.get("timeout") or 600)
            return term.execute(a.get("session_id"), a.get("command") or "", t, wait=t + 5, on_output=progress)
        if req.op == "output":
            return term.output(a.get("session_id"), int(a.get("since") or 0))
        if req.op == "cancel":
            return term.cancel(a.get("session_id"))
        if req.op == "close":
            return term.close_session(a.get("session_id"))
        if req.op == "input":
            return term.send_input(a.get("session_id"), str(a.get("text") or ""))
        if req.op == "run_once":
            return term.run_once(k, a.get("command") or "", a.get("cwd"), int(a.get("timeout") or 120), on_output=progress)
        if req.op == "elevated":
            return term.run_elevated(k, a.get("command") or "", a.get("cwd"), int(a.get("timeout") or 600))
        if req.op == "sw_find":
            return sw.find(a.get("name") or "")
        if req.op == "sw_details":
            return {"ok": True, **sw.details(a.get("id") or "")}
        if req.op == "sw_check":
            return sw.check_installed(a.get("id"), a.get("name"))
        if req.op == "sw_prepare":
            return sw.prepare(a.get("name") or a.get("id") or "", a.get("version"), bool(a.get("allow_prerelease")))
        if req.op == "sw_install_verified":
            return sw.install_verified(a.get("id") or "", a.get("version"), bool(a.get("upgrade")), a.get("scope"), on_output=progress, source=a.get("source") or "winget")
        if req.op == "sw_version":
            return sw.installed_version(a.get("name") or a.get("id") or "")
        if req.op == "sw_upgradable":
            return sw.upgradable()
        if req.op == "sw_install":
            return sw.install(a.get("id") or "", a.get("scope"), bool(a.get("upgrade")), on_output=progress)
        if req.op == "sw_uninstall":
            return sw.uninstall(a.get("id") or "", on_output=progress)
        if req.op == "sw_validate":
            return sw.validate_installer(a.get("path") or "", a.get("sha256"))
        if req.op == "svc_status":
            return sw.service_status(a.get("name") or "")
        return sw.service_action(a.get("name") or "", a.get("action") or "")

    try:
        return await run_in_threadpool(call)
    except (term.TerminalError, sw.SoftwareError) as exc:
        return {"ok": False, "code": exc.code, "error": exc.message}


class AppOpRequest(BaseModel):
    op: str
    args: dict = {}


@app.post("/apps/op")
async def apps_op(req: AppOpRequest):
    """Installed apps, running apps, opening an app from the inventory, and arranging one of its windows
    (agent/services/app_inventory.py). Never runs a path or command sent from outside."""
    from agent.services import app_inventory
    from agent.services import desktop_control
    known = ("installed", "running", "launch", "open_with", "window")
    if req.op not in known and req.op not in desktop_control.OPS:
        raise HTTPException(status_code=400, detail="Unknown apps operation")
    changing = req.op in ("launch", "open_with", "window") or req.op in desktop_control.CHANGING
    if changing and stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    if req.op in desktop_control.OPS:
        return await run_in_threadpool(desktop_control.run, req.op, req.args or {})
    return await run_in_threadpool(app_inventory.run, req.op, req.args or {})



# ─── Window & IDE Control Endpoints (Phase 10) ────────────────────────────────

class WindowActionRequest(BaseModel):
    hwnd: int
    action: str
    pid: Optional[int] = 0

class WindowSnapRequest(BaseModel):
    hwnd: int
    position: str = "left"

class AppKillRequest(BaseModel):
    pid: int
    name: Optional[str] = None

class IDEOpenRequest(BaseModel):
    ide: str
    folder: str

class IDEFileRequest(BaseModel):
    ide: str
    file_path: str
    line: Optional[int] = None


@app.get("/window/list")
async def get_window_list():
    from agent.services import app_inventory
    return {"ok": True, "windows": await run_in_threadpool(app_inventory.window_list)}


@app.post("/window/action")
async def post_window_action(req: WindowActionRequest):
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    from agent.services import app_inventory
    return await run_in_threadpool(app_inventory.window_action, req.hwnd, req.pid or 0, req.action)


@app.post("/window/snap")
async def post_window_snap(req: WindowSnapRequest):
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    from agent.services import app_inventory
    return await run_in_threadpool(app_inventory.window_snap, req.hwnd, req.position)


@app.post("/app/kill")
async def post_app_kill(req: AppKillRequest):
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    from agent.services import app_inventory
    return await run_in_threadpool(app_inventory.app_kill, req.pid, req.name)


@app.get("/ide/recent")
async def get_ide_recent_projects(ide: Optional[str] = None):
    from agent.tools import dev_apps
    return {"ok": True, "projects": await run_in_threadpool(dev_apps.recent_projects, ide)}


@app.post("/ide/open")
async def post_ide_open(req: IDEOpenRequest):
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    from agent.tools import dev_apps
    return await run_in_threadpool(dev_apps.open_ide_folder, req.ide, req.folder)


@app.post("/ide/file")
async def post_ide_file(req: IDEFileRequest):
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    from agent.tools import dev_apps
    return await run_in_threadpool(dev_apps.open_ide_file, req.ide, req.file_path, req.line)


@app.post("/browser/op")
async def browser_op(req: BrowserOpRequest):
    """One browser step. "discover": installed browsers and profiles (and which are connected); "launch": open a
    browser in a profile; anything else is done by the extension in the chosen profile (install_id)."""
    if req.op == "discover":
        conns = [{"install_id": c.install_id, "browser": c.browser, "profile_label": c.profile_label, "profile_email": c.profile_email}
                 for c in bridge.connections.values()]
        return _bd.discover(conns)
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    if req.op == "launch":
        return _bd.launch(str(req.args.get("browser", "")), req.args.get("profile_id"), req.args.get("url"))
    if req.op == "file_check":  # a PC file the user named for a form: exists, readable, allowed type and size
        from agent.services import form_files
        try:
            return form_files.inspect_pc_file(str((req.args or {}).get("path") or ""))
        except form_files.FormFileError as exc:
            return {"ok": False, "code": exc.code, "error": exc.message}
    if req.op == "file_find":  # a CV / cover letter / transcript / certificate in Documents, Desktop or Downloads (names only)
        from agent.services import form_files
        try:
            return form_files.find_documents(str((req.args or {}).get("doc_type") or ""))
        except form_files.FormFileError as exc:
            return {"ok": False, "code": exc.code, "error": exc.message}
    if req.op not in _BROWSER_OPS or not req.install_id:
        raise HTTPException(status_code=400, detail="Unknown browser operation")
    if req.op == "form_attach":
        # the files are read here on the PC (a path) or fetched from the server (a chat file), then handed to the page
        from agent.services import form_files
        a = req.args or {}
        sources = (a.get("sources") or [])[:form_files.MAX_FILES]
        try:
            files = [form_files.load(s, req.backend_url or "", req.token or "") for s in sources]
        except form_files.FormFileError as exc:
            return {"ok": False, "code": exc.code, "error": exc.message}
        for f in files:
            if not form_files.check_accept(f["name"], f["mime"], str(a.get("accept") or "")):
                return {"ok": False, "code": "not_accepted", "error": f"The form only accepts {a.get('accept')}; {f['name']} is not one of those."}
        res = await bridge.request(req.install_id, "form_attach", {"key": a.get("key"), "files": files}, timeout=90)
        return {**res, "sent": [{"name": f["name"], "size": f["size"], "mime": f["mime"]} for f in files]}
    timeout = 120 if req.op in ("web_search", "navigate", "new_tab") else 60
    args = dict(req.args or {})
    local_preview = bool(args.pop("local_preview", False))
    res = await bridge.request(req.install_id, req.op, args, timeout=timeout)
    if req.op == "screenshot" and local_preview:
        return res  # the desktop app's own Browser screen on this PC shows it; it is not uploaded anywhere
    if req.op == "screenshot" and res.get("ok") and res.get("image_base64"):
        # the picture goes to the server as a chat attachment; only its id comes back
        data = _b64.b64decode(res.pop("image_base64"))
        folder = Path(os.environ.get("TEMP") or Path.home()) / "NeuroDesk"
        folder.mkdir(parents=True, exist_ok=True)
        shot = folder / f"browser-{int(_time.time())}.jpg"
        shot.write_bytes(data)
        try:
            if req.backend_url and req.token:
                sent = _fm.upload(str(shot), req.backend_url, req.token, req.command_id)
                res.update({"file_id": sent["file_id"], "file_name": "screenshot.jpg", "size": sent["size"]})
            else:
                res.update({"ok": False, "code": "error", "error": "The screenshot could not be sent (desktop app not signed in)."})
        except _fm.FileError as exc:
            res.update({"ok": False, "code": exc.code, "error": exc.message})
        finally:
            shot.unlink(missing_ok=True)
    return res


# ─── Live Remote View & Input Injection (Phase 12 Part B) ──────────────────────────────
from agent.services import remote_view


class StreamStartRequest(BaseModel):
    session_id: str
    hwnd: Optional[int] = None
    target: str = "browser"


class StreamInputRequest(BaseModel):
    hwnd: Optional[int] = None
    action: str
    x: float = 0.5
    y: float = 0.5
    text: str = ""
    delta: int = 0
    key: str = ""


class StreamModeRequest(BaseModel):
    hwnd: Optional[int] = None
    enabled: bool = True
    width: int = 420


class StreamStopRequest(BaseModel):
    session_id: Optional[str] = None


@app.post("/screen/stream/start")
def stream_start(req: StreamStartRequest):
    return remote_view.start_stream_session(req.session_id, req.hwnd, req.target)


@app.post("/screen/stream/stop")
def stream_stop(req: StreamStopRequest):
    return remote_view.stop_stream_session(req.session_id)


@app.get("/screen/stream/frame")
def stream_frame(hwnd: Optional[int] = None, max_width: int = 720, quality: int = 60):
    return remote_view.capture_frame(hwnd, max_width, quality)


@app.post("/screen/stream/input")
def stream_input(req: StreamInputRequest):
    hwnd = req.hwnd or remote_view._state.hwnd or remote_view.find_browser_window()
    return remote_view.inject_input(hwnd, req.action, req.x, req.y, req.text, req.delta, req.key)


@app.post("/screen/stream/mobile_mode")
def stream_mobile_mode(req: StreamModeRequest):
    hwnd = req.hwnd or remote_view._state.hwnd or remote_view.find_browser_window()
    return remote_view.set_mobile_mode(hwnd, req.enabled, req.width)


@app.get("/screen/stream/status")
def stream_status_endpoint():
    return remote_view.stream_status()


# ---- direct video connection (WebRTC) for the remote view: an upgrade to the picture relay (agent/services/rtc_view.py)
from agent.services import rtc_view


class RtcOfferRequest(BaseModel):
    session_id: str
    sdp: str
    ice_servers: list = []


class RtcCandidateRequest(BaseModel):
    session_id: str
    candidate: str = ""
    sdpMid: Optional[str] = None
    sdpMLineIndex: Optional[int] = None


class RtcQualityRequest(BaseModel):
    max_width: int = 720


@app.post("/screen/rtc/offer")
async def rtc_offer(req: RtcOfferRequest):
    return await rtc_view.accept_offer(req.session_id, req.sdp, req.ice_servers)


@app.post("/screen/rtc/candidate")
async def rtc_candidate(req: RtcCandidateRequest):
    return await rtc_view.add_candidate(req.session_id, req.candidate, req.sdpMid, req.sdpMLineIndex)


@app.post("/screen/rtc/quality")
def rtc_quality(req: RtcQualityRequest):
    return rtc_view.set_quality(req.max_width)


@app.post("/screen/rtc/close")
async def rtc_close(req: StreamStopRequest):
    if req.session_id:
        await rtc_view.close_session(req.session_id)
    else:
        await rtc_view.close_all()
    return {"ok": True}


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("agent.main:app", host="127.0.0.1", port=8002, reload=False)
