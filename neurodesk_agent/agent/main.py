"""
NeuroDesk AI — Python Automation Agent
Runs as a FastAPI server on http://localhost:8002
Receives task requests from the Flutter Desktop app or backend.
"""
import json
import subprocess
from datetime import datetime
from fastapi import FastAPI, HTTPException, BackgroundTasks
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from typing import Optional, List

from agent.models.task import TaskRequest, TaskResult, CommandRequest
from agent.services.execution_service import execute
from agent.services import memory_service

app = FastAPI(title="NeuroDesk Agent", version="1.0.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

# ─── Running task tracker ────────────────────────────────────────────────────
_running_tasks: dict = {}   # task_id -> {status, result, started_at}
_task_counter = 0


def _next_id() -> int:
    global _task_counter
    _task_counter += 1
    return _task_counter


# ─── Endpoints ───────────────────────────────────────────────────────────────

@app.get("/")
def home():
    return {"message": "NeuroDesk Agent Running", "version": "1.0.0"}


@app.get("/status")
def get_status():
    import psutil
    mem = psutil.virtual_memory()
    return {
        "status": "online",
        "cpu_percent": psutil.cpu_percent(interval=0.2),
        "memory_percent": mem.percent,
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


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("agent.main:app", host="0.0.0.0", port=8002, reload=False)
