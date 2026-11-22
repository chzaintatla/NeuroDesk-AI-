"""
Central dispatcher: routes a TaskRequest to the appropriate tool function
and returns a TaskResult.
"""
import json
from typing import Callable, List, Optional
from agent.models.task import TaskRequest, TaskResult, PlanStep, StepResult, PlanResult
from agent.tools import file_tool, application_tool, browser_tool, email_tool, system_tool, gui_tool
from agent.remote.control_lock import FocusLost, Stopped, control
from agent.services import stop_control


def execute(task: TaskRequest) -> TaskResult:
    if stop_control.is_stopped():
        return TaskResult(status="cancelled", output="Emergency stop is active", exit_code=-1)

    tool = task.tool.lower()
    action = task.action.lower()
    target = task.target
    params = task.params or {}

    try:
        control.checkpoint()  # waits while the user has control
        # ── Direct PowerShell override ─────────────────────────────────
        if task.powershell_command or tool == "powershell":
            cmd = task.powershell_command or target
            out = system_tool.execute_command(cmd, shell="powershell")
            output = out.get("stdout", "").strip()
            if out.get("stderr", "").strip():
                output += ("\n" + out["stderr"].strip()) if output else out["stderr"].strip()
            return TaskResult(
                status=out.get("status", "error"),
                output=output,
                exit_code=out.get("exit_code", -1),
                error=out.get("error"),
            )

        # ── File tool ─────────────────────────────────────────────────
        if tool == "file":
            if action == "search":
                out = file_tool.search_file(target, params.get("root"))
            elif action == "create":
                out = file_tool.create_file(target, params.get("content", ""))
            elif action == "delete":
                out = file_tool.delete_file(target)
            elif action == "move":
                out = file_tool.move_file(target, params["destination"])
            elif action == "rename":
                out = file_tool.rename_file(target, params["new_name"])
            elif action == "list":
                out = file_tool.list_directory(target or None)
            else:
                out = file_tool.search_file(target)
            return TaskResult(status="success", output=json.dumps(out))

        # ── Application tool ──────────────────────────────────────────
        if tool == "application":
            if action == "open":
                out = application_tool.open_app(target)
            elif action == "close":
                out = application_tool.close_app(target)
            elif action == "install":
                out = application_tool.install_app(target)
            elif action == "uninstall":
                out = application_tool.uninstall_app(target)
            elif action == "list":
                out = application_tool.list_installed()
            else:
                out = application_tool.open_app(target)
            return TaskResult(
                status=out.get("status", "success"),
                output=out.get("stdout", "") or out.get("apps", ""),
                exit_code=out.get("exit_code", 0),
            )

        # ── Browser tool ──────────────────────────────────────────────
        if tool == "browser":
            if action == "open":
                out = browser_tool.open_website(target) if target.startswith("http") or "." in target else browser_tool.open_browser(target)
            elif action == "search":
                out = browser_tool.google_search(target)
            elif action == "download":
                out = browser_tool.download_file(target, params.get("destination"))
            else:
                out = browser_tool.open_website(target)
            return TaskResult(
                status=out.get("status", "success"),
                output=out.get("stdout", ""),
                exit_code=out.get("exit_code", 0),
            )

        # ── Email tool ────────────────────────────────────────────────
        if tool == "email":
            if action == "send":
                out = email_tool.send_email(
                    to=params.get("to", target),
                    subject=params.get("subject", "No Subject"),
                    body=params.get("body", ""),
                )
            elif action == "open":
                out = email_tool.open_email_client()
            elif action == "read" or action == "summarize":
                out = email_tool.summarize_recent(params.get("count", 5))
            else:
                out = email_tool.open_email_client()
            return TaskResult(
                status=out.get("status", "success"),
                output=json.dumps(out),
            )

        # ── GUI tool — forwarded to the Session Worker; see gui_tool.py ──
        if tool == "gui":
            if action == "keyboard":
                out = gui_tool.keyboard(text=params.get("text"), keys=params.get("keys"))
            elif action == "mouse":
                out = gui_tool.mouse(action=params.get("mouse_action", "move"), x=params.get("x"), y=params.get("y"))
            elif action == "screenshot":
                out = gui_tool.screenshot()
            else:
                out = {"status": "error", "error": f"Unknown gui action: {action}"}
            return TaskResult(
                status=out.get("status", "error"),
                output=out.get("image_base64", ""),
                error=out.get("error"),
            )

        # ── System tool ───────────────────────────────────────────────
        if tool == "system":
            if action == "info":
                out = system_tool.get_system_info()
                return TaskResult(status="success", output=json.dumps(out))
            elif action == "shutdown":
                out = system_tool.shutdown(params.get("delay", 5))
            elif action == "restart":
                out = system_tool.restart(params.get("delay", 5))
            elif action == "kill":
                out = system_tool.kill_process(target)
                return TaskResult(status="success", output=json.dumps(out))
            elif action == "processes":
                out = system_tool.list_processes()
                return TaskResult(status="success", output=json.dumps(out))
            else:
                out = system_tool.execute_command(target)
            return TaskResult(
                status=out.get("status", "success"),
                output=out.get("stdout", "") or out.get("output", ""),
                exit_code=out.get("exit_code", 0),
                error=out.get("error"),
            )

        # ── General fallback — run as PS command ──────────────────────
        out = system_tool.execute_command(target)
        return TaskResult(
            status=out.get("status", "success"),
            output=out.get("stdout", ""),
            exit_code=out.get("exit_code", 0),
        )

    except (Stopped, FocusLost) as e:
        return TaskResult(status="cancelled", output=e.message, exit_code=-1)
    except Exception as e:
        return TaskResult(status="error", output="", error=str(e), exit_code=-1)


# ─── Multi-step plan execution ────────────────────────────────────────────
#
# This is the agent-side half of the "PLAN -> EXECUTE -> OBSERVE -> re-plan"
# loop from the architecture doc. Genuine re-planning needs the LLM, which
# lives in the backend, so this layer's job is narrower: run each step in
# order, reconcile a failure against a short list of known-benign cases
# (e.g. "close" an app that's already closed) before giving up on it, and
# stop the remaining steps rather than plough on after a real failure.

_BENIGN_CLOSE_MARKERS = ("cannot find a process", "no process", "not running")


def _reconcile(step: PlanStep, result: TaskResult) -> TaskResult:
    """Turn a handful of known-harmless failures into successes so a plan like
    'close Notepad, open VS Code' doesn't abort just because Notepad wasn't
    open to begin with."""
    if result.status == "success":
        return result
    text = f"{result.output} {result.error or ''}".lower()
    if step.action == "close" and any(marker in text for marker in _BENIGN_CLOSE_MARKERS):
        return TaskResult(status="success", output="Already closed", exit_code=0)
    return result


def _step_to_task(step: PlanStep) -> TaskRequest:
    return TaskRequest(
        tool=step.tool,
        action=step.action,
        target=step.target,
        params=step.params,
        powershell_command=step.powershell_command,
    )


def execute_plan(
    steps: List[PlanStep],
    stop_on_error: bool = True,
    on_step_complete: Optional[Callable[[StepResult], None]] = None,
) -> PlanResult:
    """Run every step in `steps` in order. Calls `on_step_complete` after each
    step (used to push progress back to the backend) and halts the remaining
    steps on the first unrecovered failure unless stop_on_error is False."""
    results: List[StepResult] = []

    for i, step in enumerate(steps):
        control.note(f"{step.tool}: {step.action} {step.target}".strip(), i + 1, len(steps))
        raw_result = execute(_step_to_task(step))
        result = _reconcile(step, raw_result)

        step_result = StepResult(
            index=i,
            tool=step.tool,
            action=step.action,
            target=step.target,
            status=result.status,
            output=result.output,
            exit_code=result.exit_code,
            error=result.error,
            recovered=(result.status == "success" and raw_result.status != "success"),
        )
        results.append(step_result)

        if on_step_complete:
            try:
                on_step_complete(step_result)
            except Exception:
                pass  # progress reporting must never break execution

        if step_result.status == "cancelled" or (step_result.status != "success" and stop_on_error):
            break

    completed = sum(1 for r in results if r.status == "success")
    total = len(steps)
    if completed == total:
        overall = "completed"
    elif completed == 0:
        overall = "failed"
    else:
        overall = "partial"

    return PlanResult(status=overall, steps=results, completed_steps=completed, total_steps=total)
