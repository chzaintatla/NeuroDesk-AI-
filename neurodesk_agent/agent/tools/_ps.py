"""Safe PowerShell building: values go in as single-quoted literals, where PowerShell
expands nothing ($, backticks, ;, quotes), so a name or URL can never run a command."""
import re
import subprocess

_URL = re.compile(r"^https?://[^\s'\"`]+$", re.I)


def q(value) -> str:
    return "'" + str(value).replace("'", "''") + "'"


def is_web_url(url: str) -> bool:
    return bool(_URL.match(url or ""))


def run(script: str, timeout: int = 30) -> dict:
    result = subprocess.run(
        ["powershell", "-NonInteractive", "-Command", script],
        capture_output=True, text=True, timeout=timeout
    )
    return {
        "stdout": result.stdout.strip(),
        "stderr": result.stderr.strip(),
        "exit_code": result.returncode,
        "status": "success" if result.returncode == 0 else "error",
    }
