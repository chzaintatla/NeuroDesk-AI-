"""
Central dispatcher: routes a TaskRequest to the appropriate tool function
and returns a TaskResult.
"""
import json
import subprocess
from agent.models.task import TaskRequest, TaskResult
from agent.tools import file_tool, application_tool, browser_tool, email_tool, system_tool


def execute(task: TaskRequest) -> TaskResult:
    tool = task.tool.lower()
    action = task.action.lower()
    target = task.target
    params = task.params or {}

    try:
        # ── Direct PowerShell override ─────────────────────────────────
        if task.powershell_command or tool == "powershell":
            cmd = task.powershell_command or target
            result = subprocess.run(
                ["powershell", "-NonInteractive", "-Command", cmd],
                capture_output=True, text=True, timeout=60
            )
            output = result.stdout.strip() + ("\n" + result.stderr.strip() if result.stderr.strip() else "")
            return TaskResult(
                status="success" if result.returncode == 0 else "error",
                output=output,
                exit_code=result.returncode,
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

    except Exception as e:
        return TaskResult(status="error", output="", error=str(e), exit_code=-1)
