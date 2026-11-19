"""What NeuroDesk knows about software before it installs anything (Phase 13): the curated apps with their official sites and
signers, which version to pick, and whether this PC can run it.

Everything here is pure (no winget, no network) so it can be tested exactly. agent/services/software.py does the winget calls."""
import re
from typing import Optional

# The ten apps NeuroDesk installs by name. id: the winget package; official_url: the publisher's own download page (shown to the
# user, never fetched from); signers: words that must appear in the installer's Authenticode signer; source "msstore" apps are
# signed and checked by the Microsoft Store instead of an installer hash.
CURATED = {
    "anydesk": {"name": "AnyDesk", "id": "AnyDesk.AnyDesk", "publisher": "AnyDesk Software GmbH", "official_url": "https://anydesk.com/en/downloads/windows",
                "signers": ["AnyDesk Software GmbH"], "aliases": ["anydesk", "any desk"], "remote_access": True},
    "vscode": {"name": "Visual Studio Code", "id": "Microsoft.VisualStudioCode", "publisher": "Microsoft Corporation", "official_url": "https://code.visualstudio.com/download",
               "signers": ["Microsoft Corporation"], "aliases": ["vs code", "vscode", "visual studio code", "code"]},
    "cursor": {"name": "Cursor", "id": "Anysphere.Cursor", "publisher": "Anysphere", "official_url": "https://www.cursor.com/downloads",
               "signers": ["Anysphere"], "aliases": ["cursor", "cursor ide"]},
    "antigravity": {"name": "Antigravity", "id": "Google.Antigravity", "publisher": "Google", "official_url": "https://antigravity.google/download",
                    "signers": ["Google LLC", "Google"], "aliases": ["antigravity", "google antigravity", "antigravity ide"]},
    "chrome": {"name": "Google Chrome", "id": "Google.Chrome", "publisher": "Google LLC", "official_url": "https://www.google.com/chrome/",
               "signers": ["Google LLC"], "aliases": ["chrome", "google chrome"]},
    "python": {"name": "Python 3.13", "id": "Python.Python.3.13", "publisher": "Python Software Foundation", "official_url": "https://www.python.org/downloads/windows/",
               "signers": ["Python Software Foundation"], "aliases": ["python", "python 3", "python3", "python 3.13"]},
    "node": {"name": "Node.js (LTS)", "id": "OpenJS.NodeJS.LTS", "publisher": "OpenJS Foundation", "official_url": "https://nodejs.org/en/download",
             "signers": ["OpenJS Foundation", "Node.js Foundation"], "aliases": ["node", "nodejs", "node.js", "node js"]},
    "git": {"name": "Git for Windows", "id": "Git.Git", "publisher": "The Git Development Community", "official_url": "https://git-scm.com/download/win",
            "signers": ["Johannes Schindelin", "Git for Windows", "Git Development Community"], "aliases": ["git", "git for windows"]},
    "zoom": {"name": "Zoom Workplace", "id": "Zoom.Zoom", "publisher": "Zoom", "official_url": "https://zoom.us/download",
             "signers": ["Zoom Video Communications", "Zoom Communications"], "aliases": ["zoom", "zoom workplace"]},
    "whatsapp": {"name": "WhatsApp", "id": "9NKSQGP7F2NH", "source": "msstore", "publisher": "WhatsApp Inc.", "official_url": "https://www.whatsapp.com/download",
                 "signers": ["Microsoft Store"], "aliases": ["whatsapp", "whats app", "whatsapp desktop"]},
}
_BY_ALIAS = {a: k for k, v in CURATED.items() for a in v["aliases"]}
_BY_ID = {v["id"].lower(): k for k, v in CURATED.items()}

# a version that is not a normal release
_PRE = re.compile(r"(?:^|[.\-_ ])(alpha|beta|rc|preview|pre|insiders?|nightly|dev|canary|snapshot|unstable|test|experimental|eap)\d*(?:$|[.\-_ ])", re.I)


def curated_for(name_or_id: str) -> Optional[dict]:
    """The curated entry for a spoken name ("vs code", "AnyDesk") or a package id; None for anything else."""
    n = re.sub(r"\s+", " ", (name_or_id or "").strip().lower())
    key = _BY_ALIAS.get(n) or _BY_ID.get(n)
    return {"key": key, **CURATED[key]} if key else None


def parse_versions(text: str) -> list:
    """The version column of `winget show --versions`, newest first as winget prints it: the lines after the "Version" heading (the dashed
    line under it may already have been cleaned away)."""
    out, started = [], False
    for line in (text or "").split(chr(10)):
        s = line.strip()
        if not started:
            started = s == "Version"
            continue
        if s and not re.fullmatch(r"-{3,}", s):
            out.append(s)
    return out


def is_prerelease(version: str) -> bool:
    return bool(_PRE.search(version or ""))


def _key(v: str) -> tuple:
    return tuple(int(p) if p.isdigit() else 0 for p in re.split(r"[.\-+_]", v or "") if p != "")


def pick_version(versions: list, want: Optional[str] = None, allow_prerelease: bool = False) -> Optional[str]:
    """The version to install: the one asked for (it must exist), else the newest stable one. A beta / preview / insider build is
    only chosen when asked for by name or when `allow_prerelease` is set."""
    if want:
        w = want.strip().lower().lstrip("v")
        exact = next((v for v in versions if v.lower() == w), None)
        if exact:
            return exact
        starts = [v for v in versions if v.lower().startswith(w + ".")]
        return max(starts, key=_key) if starts else None
    pool = versions if allow_prerelease else [v for v in versions if not is_prerelease(v)]
    return max(pool, key=_key) if pool else None


def admin_hint(installer_type: str, source: str = "winget") -> str:
    """Whether Windows will ask for administrator rights, as far as the installer type says: "yes", "no" or "maybe"."""
    t = (installer_type or "").lower()
    if source == "msstore" or t in ("msix", "appx", "msstore"):
        return "no"
    if t in ("msi", "wix", "burn"):
        return "yes"
    return "maybe"


def os_build_number(build: str) -> int:
    """19045 from "10.0.19045" (also "10.0.19045.5011")."""
    parts = re.findall(r"\d+", build or "")
    return int(parts[2]) if len(parts) >= 3 else 0


def compatibility(profile: dict, info: dict, size_bytes: Optional[int] = None) -> dict:
    """Can this PC take the installer? {"ok", "blocking": [...], "warnings": [...]}. Blocking reasons stop the install; warnings are
    shown. Uses only what the PC and the manifest say; nothing is guessed."""
    blocking, warnings = [], []
    arch = (profile.get("architecture") or "").lower()
    want = (info.get("installer_architecture") or info.get("architecture") or "").lower()
    if want:
        if want in ("arm64",) and arch in ("amd64", "x64", "x86_64"):
            blocking.append("This installer is for ARM64 PCs, and this PC is x64.")
        elif want in ("x64", "amd64") and arch == "arm64":
            warnings.append("This installer is for x64; Windows on ARM runs it through emulation, which can be slower.")
        elif want == "x86" and arch in ("amd64", "x64", "arm64"):
            warnings.append("This is a 32-bit installer; it runs fine on this PC.")
    need = os_build_number(info.get("minimum_os_version") or "")
    have = os_build_number(profile.get("build") or "")
    if need and have and have < need:
        blocking.append(f"This needs Windows build {need} or newer; this PC has build {have}.")
    free = profile.get("free_disk_gb")
    if size_bytes and isinstance(free, (int, float)) and free:
        need_gb = max(1.0, size_bytes * 3 / 1024 ** 3)  # the download, its unpacked files, and room to spare
        if free < need_gb:
            blocking.append(f"Not enough free disk space on {profile.get('system_drive') or 'the system drive'}: {free:.1f} GB free, about {need_gb:.1f} GB needed.")
        elif free < need_gb * 2:
            warnings.append(f"Disk space is tight: {free:.1f} GB free.")
    return {"ok": not blocking, "blocking": blocking, "warnings": warnings}


def signer_ok(signer: str, publisher: str, curated: Optional[dict] = None) -> bool:
    """Is the installer's signing certificate the publisher's? For a curated app its listed signers must appear; otherwise the
    publisher's name (words of 4+ letters, ignoring Inc / Ltd / Corporation ...) must appear in the signer."""
    s = (signer or "").lower()
    if not s:
        return False
    if curated:
        return any(w.lower() in s for w in curated.get("signers") or [])
    words = [w for w in re.findall(r"[a-z0-9]{4,}", (publisher or "").lower()) if w not in {"corporation", "limited", "software", "systems", "technologies", "foundation", "company"}]
    return bool(words) and any(w in s for w in words)
