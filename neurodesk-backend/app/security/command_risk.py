"""CommandRiskAnalyzer: how much a shell command can change, judged from what it does (not which shell runs it).

low       read-only: versions, listings, system information, status, git status/log/diff
medium    changes limited to a project or the user: package installs from registries, creating / copying files,
          builds and tests, starting dev servers, git commit / pull
high      system-wide or hard to undo: services, registry, firewall / network config, scheduled tasks, accounts,
          installing / removing software, killing processes, recursive deletes, unknown scripts from the internet
critical  can destroy data or the system: formatting, partitioning, boot configuration, wiping, mass deletes of
          drives or system folders, shutdown / restart
blocked   never run: turning off security protections, reading stored credentials, hiding activity

low runs under the normal permission rules; medium needs the user's terminal permission; high and critical are
always confirmed in the chat with the reason shown, even when terminal commands are set to "always allow"."""

import re
from dataclasses import dataclass, field
from typing import List

from app.tools.registry import _FORBIDDEN

LEVELS = ("low", "medium", "high", "critical", "blocked")

_CRITICAL = [
    (r"\bformat(\.com)?\s+[a-z]:", "formats a drive"),
    (
        r"\b(diskpart|Clear-Disk|Initialize-Disk|Remove-Partition|New-Partition|Format-Volume)\b",
        "changes disks or partitions",
    ),
    (r"\bbcdedit\b|\bbootrec\b|\bbcdboot\b", "changes how Windows starts"),
    (r"\bcipher\s+/w\b|\bsdelete\b", "wipes free space or files"),
    (
        r"\b(Remove-Item|rm|del|erase|rd|rmdir)\b[^|;&]*\s([a-z]:\\?\s*$|[a-z]:\\(windows|program files|users)\b|[\"']?[a-z]:\\\*)",
        "deletes a drive or a system folder",
    ),
    (r"\b(shutdown|Stop-Computer|Restart-Computer)\b", "shuts down or restarts the PC"),
    (r"\bvssadmin\s+delete\b|\bwbadmin\s+delete\b", "deletes backups or restore points"),
    (r"\bDrop\s+(Database|Table)\b", "destroys a database"),
]
_HIGH = [
    (
        r"\b(Stop|Start|Restart|Set|New|Remove)-Service\b|\bsc(\.exe)?\s+(stop|start|config|delete|create)\b|\bnet\s+(stop|start)\b",
        "changes a Windows service",
    ),
    (
        r"\breg(\.exe)?\s+(add|delete|import|load|restore)\b|\b(Set|New|Remove)-ItemProperty\b.*\bHK(LM|CU|EY)|\bHKLM:",
        "edits the registry",
    ),
    (
        r"\bnetsh\b|\b(New|Set|Remove)-NetFirewall|\b(Set|New|Remove)-Net(IPAddress|Adapter|Route)|\broute\s+(add|delete)\b",
        "changes network or firewall settings",
    ),
    (
        r"\bnet\s+(user|localgroup)\b|\b(New|Remove|Set|Add)-Local(User|GroupMember|Group)\b",
        "changes user accounts or groups",
    ),
    (r"\b(icacls|takeown|cacls)\b|\bSet-Acl\b", "changes file permissions or ownership"),
    (r"\bschtasks\b|\bRegister-ScheduledTask\b|\bUnregister-ScheduledTask\b", "changes scheduled tasks"),
    (
        r"\bwinget\s+(install|uninstall|upgrade)\b|\bchoco\s+(install|uninstall|upgrade)\b|\bscoop\s+(install|uninstall)\b|\bmsiexec\b|\bAdd-AppxPackage\b|\bRemove-AppxPackage\b",
        "installs or removes software",
    ),
    (r"\b(Stop-Process|taskkill|kill)\b", "ends processes"),
    (r"\b(Remove-Item|rm|del|erase|rd|rmdir)\b.*(-Recurse|-r\b|/s\b)", "deletes folders and everything in them"),
    (
        r"(iwr|Invoke-WebRequest|irm|Invoke-RestMethod|curl|wget)\b[^|]*\|\s*(iex|Invoke-Expression|powershell|cmd|sh|bash)\b",
        "runs a script straight from the internet",
    ),
    (
        r"\bSet-ExecutionPolicy\b|\bsetx\b.*\s/m\b|\[Environment\]::SetEnvironmentVariable\([^)]*Machine",
        "changes system-wide settings",
    ),
    (r"\b(bcdedit|Enable-WindowsOptionalFeature|Disable-WindowsOptionalFeature|dism)\b", "changes Windows features"),
    (r"\bgit\s+(push\s+.*--force|reset\s+--hard|clean\s+-[a-z]*f)", "rewrites or discards git history / files"),
]
_MEDIUM = [
    (r"\b(pip|pip3|py\s+-m\s+pip|python\s+-m\s+pip)\s+(install|uninstall)\b", "installs Python packages"),
    (r"\b(npm|pnpm|yarn)\s+(install|i|add|remove|ci|update)\b", "installs Node packages"),
    (
        r"\b(flutter|dart)\s+(pub\s+(get|upgrade|add|remove)|create|build|clean|run|test)\b",
        "runs Flutter / Dart tooling",
    ),
    (r"\b(python|py|node|dotnet|java|gradlew?|mvn|cargo|go)\b\s+\S", "runs a program or script"),
    (
        r"\b(New-Item|mkdir|md|Copy-Item|copy|xcopy|robocopy|Move-Item|move|ren|Rename-Item|Set-Content|Add-Content|Out-File|Compress-Archive|Expand-Archive)\b|>>?\s*\S",
        "creates or changes files",
    ),
    (r"\b(Remove-Item|rm|del|erase)\b", "deletes files"),
    (r"\bgit\s+(commit|pull|push|checkout|switch|merge|rebase|stash|add|init|clone)\b", "changes a git repository"),
    (r"\b(Start-Process|start)\b", "starts a program"),
    (r"\bsetx\b|\$env:\w+\s*=", "sets environment variables"),
    (r"\b(alembic|manage\.py\s+migrate)\b", "changes a database schema"),
]
_LOW = re.compile(
    r"^\s*(?:(?:[\w.-]+(?:\.exe)?\s+(?:--?version|-v|version|-V)\b.*)|"
    r"(?:Get-[A-Za-z]+|Test-Path|Test-Connection|Resolve-DnsName|Select-String|Measure-Object|Format-\w+|Sort-Object|Select-Object|Where-Object|"
    r"Write-Output|Write-Host|echo|dir|ls|ll|cd|Set-Location|pwd|type|cat|more|where|where\.exe|whoami|hostname|ver|systeminfo|ipconfig|"
    r"tasklist|netstat|ping|tracert|nslookup|wmic|tree|findstr|sort|set|path|\$PSVersionTable|\$env:\w+|"
    r"git\s+(status|log|diff|branch|remote|show|config\s+--get)|flutter\s+(doctor|devices|--version)|dart\s+--version|"
    r"(pip|pip3)\s+(list|show|freeze)|npm\s+(ls|list|view|-v)|node\s+-v|python\s+-V|winget\s+(list|search|show)|sc\s+query|net\s+start\s*$)\b)",
    re.I,
)


@dataclass
class Risk:
    level: str
    reasons: List[str] = field(default_factory=list)
    needs_admin: bool = False

    @property
    def confirm_in_chat(self) -> bool:
        return self.level in ("high", "critical")

    @property
    def permission_action(self) -> str:
        return {"low": "read", "medium": "run", "high": "execute", "critical": "execute"}.get(self.level, "execute")


def _parts(command: str) -> list:
    """Each command in a line ("a; b", "a && b", "a | b" are looked at one by one)."""
    return [p.strip() for p in re.split(r";|&&|\|\||\n|(?<![|])\|(?![|])|(?<!&)&(?!&)", command or "") if p.strip()]


def analyze(command: str) -> Risk:
    text = command or ""
    if _FORBIDDEN.search(text) or re.search(
        r"Set-MpPreference|DisableRealtimeMonitoring|Add-MpPreference|netsh\s+advfirewall\s+set\s+\S+\s+state\s+off|"
        r"Uninstall-WindowsFeature\s+Windows-Defender|sc\s+(stop|config)\s+windefend",
        text,
        re.I,
    ):
        return Risk("blocked", ["would weaken the PC's security, touch saved credentials, or hide what NeuroDesk does"])
    for level, rules in (("critical", _CRITICAL), ("high", _HIGH)):
        reasons = [why for rx, why in rules if re.search(rx, text, re.I)]
        if reasons:
            return Risk(
                level,
                reasons,
                needs_admin=level == "critical"
                or any(
                    w in " ".join(reasons)
                    for w in (
                        "service",
                        "registry",
                        "network",
                        "accounts",
                        "permissions",
                        "Windows features",
                        "system-wide",
                    )
                ),
            )
    parts = _parts(text)
    if parts and all(_LOW.match(p) for p in parts) and not re.search(r"(?<![-=])>", text):  # a redirect writes a file
        return Risk("low", ["reads information only"])
    reasons = [why for rx, why in _MEDIUM if re.search(rx, text, re.I)]
    return Risk("medium", reasons or ["runs a command that may change things"])
