"""FileManagerService: every file operation NeuroDesk does on this PC, in one place, with its own safety checks.

Paths always come from outside (the server, a phone, a chat message) and are never trusted: each one is made
absolute and canonical here, refused if it is a device path or has wildcard characters, and refused for writes
inside Windows' own folders. Links and junctions are listed but never followed out of the folder being worked on.

Nothing here runs a file: "open" shows a folder in Explorer, and opens a document with its default app only for
ordinary document types (never programs or scripts). Deleting goes to the Recycle Bin. ZIPs are checked after
they are made; archives are checked for "../" tricks and size bombs before anything is extracted.
"""
import ctypes
import hashlib
import os
import shutil
import stat
import string
import time
import zipfile
from datetime import datetime, timedelta
from pathlib import Path
from typing import Callable, Optional

MAX_LIST = 2000
MAX_SEARCH_RESULTS = 200
SEARCH_SECONDS = 25
MAX_ZIP_SOURCE = 2 * 1024 ** 3      # 2 GB of input
MAX_ZIP_FILES = 50_000
MAX_UPLOAD = 100 * 1024 ** 2        # the server's attachment limit
MAX_EXTRACT = 4 * 1024 ** 3
MAX_RATIO = 200                     # an entry that expands more than this is treated as a zip bomb

_SKIP_DIRS = {"node_modules", ".git", "$Recycle.Bin", "System Volume Information", "__pycache__", ".venv", "venv", ".dart_tool"}
_SECRET_NAMES = {".env", "id_rsa", "id_ed25519", "credentials", "credentials.json", ".npmrc", ".pypirc", "secrets.json", "key.pem"}
_OPENABLE = {".pdf", ".txt", ".md", ".csv", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".odt", ".rtf",
             ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".svg", ".mp3", ".wav", ".mp4", ".mkv", ".avi", ".mov",
             ".zip", ".json", ".xml", ".html", ".log"}
_RESERVED = {"con", "prn", "aux", "nul", *(f"com{i}" for i in range(1, 10)), *(f"lpt{i}" for i in range(1, 10))}


class FileError(Exception):
    def __init__(self, message: str, code: str = "error"):
        super().__init__(message)
        self.message, self.code = message, code


# ---------------------------------------------------------------- paths

def _protected_roots() -> list:
    roots = [os.environ.get("SystemRoot") or r"C:\Windows", os.environ.get("ProgramFiles") or r"C:\Program Files",
             os.environ.get("ProgramFiles(x86)") or r"C:\Program Files (x86)", os.environ.get("ProgramData") or r"C:\ProgramData"]
    return [Path(r).resolve() for r in roots]


def resolve(raw: str, must_exist: bool = True) -> Path:
    raw = (raw or "").strip().strip('"')
    if not raw:
        raise FileError("No path given.", "bad_path")
    if raw.startswith(("\\\\?\\", "\\\\.\\", "//?/", "//./")) or any(c in raw for c in "*?<>|\"\x00"):
        raise FileError("That is not an ordinary file or folder path.", "bad_path")
    p = Path(raw).expanduser()
    if not p.is_absolute():
        raise FileError("Give the full path (for example D:\\Projects).", "bad_path")
    p = Path(os.path.realpath(p))  # canonical: "..", short names and links resolved
    if must_exist and not p.exists():
        raise FileError(f"{p} does not exist (it may have been moved, deleted, or its drive disconnected).", "not_found")
    if p.name.split(".")[0].lower() in _RESERVED:
        raise FileError("That name is reserved by Windows.", "bad_path")
    return p


def check_writable(p: Path) -> None:
    """Refuses changes to Windows' own folders and whole drives."""
    if p == Path(p.anchor):
        raise FileError("NeuroDesk does not change a whole drive.", "protected")
    for root in _protected_roots():
        if p == root or root in p.parents:
            raise FileError(f"NeuroDesk does not change files inside {root}.", "protected")


def _inside(child: Path, root: Path) -> bool:
    try:
        Path(os.path.realpath(child)).relative_to(root)
        return True
    except ValueError:
        return False


def _is_link(p: Path) -> bool:
    try:
        st = os.lstat(p)
    except OSError:
        return False
    return stat.S_ISLNK(st.st_mode) or bool(getattr(st, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)


def _hidden(p: Path) -> bool:
    try:
        attrs = getattr(os.stat(p), "st_file_attributes", 0)
    except OSError:
        return True
    return bool(attrs & (stat.FILE_ATTRIBUTE_HIDDEN | stat.FILE_ATTRIBUTE_SYSTEM))


def _entry(p: Path) -> dict:
    try:
        st = p.stat()
        is_dir = p.is_dir()
        return {"name": p.name or str(p), "path": str(p), "kind": "folder" if is_dir else "file",
                "ext": "" if is_dir else p.suffix.lower(), "size": None if is_dir else st.st_size,
                "modified": datetime.fromtimestamp(st.st_mtime).isoformat(timespec="seconds"), "link": _is_link(p)}
    except OSError as exc:
        return {"name": p.name, "path": str(p), "kind": "unknown", "error": exc.strerror or "not readable"}


# ---------------------------------------------------------------- discovery

def list_drives() -> dict:
    drives = []
    mask = ctypes.windll.kernel32.GetLogicalDrives() if os.name == "nt" else 0
    for i, letter in enumerate(string.ascii_uppercase):
        if not mask & (1 << i):
            continue
        root = f"{letter}:\\"
        kind = ctypes.windll.kernel32.GetDriveTypeW(root)  # 2 removable, 3 fixed, 4 network, 5 cd, 6 ram
        label_buf = ctypes.create_unicode_buffer(261)
        has_volume = ctypes.windll.kernel32.GetVolumeInformationW(root, label_buf, 261, None, None, None, None, 0)
        free, total = ctypes.c_ulonglong(0), ctypes.c_ulonglong(0)
        ok = ctypes.windll.kernel32.GetDiskFreeSpaceExW(root, None, ctypes.byref(total), ctypes.byref(free))
        drives.append({"letter": f"{letter}:", "path": root, "label": label_buf.value if has_volume else "",
                       "type": {2: "removable", 3: "fixed", 4: "network", 5: "cd", 6: "ram"}.get(kind, "other"),
                       "available": bool(ok and has_volume), "total": total.value if ok else None, "free": free.value if ok else None})
    places = []
    home = Path.home()
    for name in ("Desktop", "Documents", "Downloads", "Pictures", "Music", "Videos"):
        p = home / name
        if p.is_dir():
            places.append({"name": name, "path": str(p)})
    return {"drives": drives, "places": places}


def list_directory(path: str, sort: str = "name", descending: bool = False, show_hidden: bool = False, query: str = "") -> dict:
    p = resolve(path)
    if not p.is_dir():
        raise FileError(f"{p} is not a folder.", "not_folder")
    try:
        children = list(p.iterdir())
    except PermissionError:
        raise FileError(f"Windows does not allow reading {p}.", "denied")
    except OSError as exc:
        raise FileError(f"{p} could not be read ({exc.strerror}).", "unavailable")
    q = query.strip().lower()
    items = [_entry(c) for c in children if (show_hidden or not _hidden(c)) and (not q or q in c.name.lower())]
    key = {"name": lambda e: e["name"].lower(), "size": lambda e: e.get("size") or 0,
           "modified": lambda e: e.get("modified") or "", "type": lambda e: (e.get("ext") or "", e["name"].lower())}.get(sort)
    if key is None:
        raise FileError("Sort by name, size, modified or type.", "bad_args")
    items.sort(key=key, reverse=descending)
    items.sort(key=lambda e: e["kind"] != "folder")  # folders first, keeping the chosen order within each group
    parent = str(p.parent) if p.parent != p else None
    return {"path": str(p), "parent": parent, "items": items[:MAX_LIST], "truncated": len(items) > MAX_LIST, "total": len(items)}


def details(path: str, folder_size: bool = False) -> dict:
    p = resolve(path)
    out = _entry(p)
    if p.is_dir() and folder_size:
        files, size = 0, 0
        for f in _walk_files(p, time_budget=20):
            files += 1
            size += f.stat().st_size
        out.update({"files": files, "size": size})
    if p.is_file() and p.stat().st_size <= 512 * 1024 ** 2:
        out["sha256"] = checksum(p)
    return out


def checksum(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _walk_files(root: Path, time_budget: float = 60, include_secrets: bool = True):
    """Files under root, not following links or junctions, skipping build/system folders."""
    end = time.time() + time_budget
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        if time.time() > end:
            return
        dirnames[:] = [d for d in dirnames if d not in _SKIP_DIRS and not _is_link(Path(dirpath) / d)]
        for name in filenames:
            f = Path(dirpath) / name
            if _is_link(f) or (not include_secrets and name.lower() in _SECRET_NAMES):
                continue
            yield f


def search_folders(root: str, name: str, max_results: int = 30, cancelled: Callable[[], bool] = lambda: False) -> dict:
    """Folders under root whose name contains every word of `name` (links and build folders skipped)."""
    base = resolve(root)
    words = [w for w in name.lower().split() if w]
    if not words:
        raise FileError("Which folder name should I look for?", "bad_args")
    results, complete, end = [], True, time.time() + SEARCH_SECONDS
    for dirpath, dirnames, _ in os.walk(base, followlinks=False):
        if cancelled() or time.time() > end:
            complete = False
            break
        dirnames[:] = [d for d in dirnames if d not in _SKIP_DIRS and not d.startswith(".") and not _is_link(Path(dirpath) / d)]
        for d in dirnames:
            if all(w in d.lower() for w in words):
                results.append(_entry(Path(dirpath) / d))
        if len(results) >= max_results:
            complete = False
            break
    results.sort(key=lambda e: (e["name"].lower() != name.lower(), e["path"].count(os.sep)))  # exact names, then shallow ones
    return {"root": str(base), "results": results[:max_results], "complete": complete}


def search(root: str, name: str = "", ext: str = "", modified: str = "", max_results: int = 100,
           cancelled: Callable[[], bool] = lambda: False) -> dict:
    """Files under one folder or drive whose name contains `name`, of type `ext`, modified `today`/`yesterday`/
    `week`/a date. Only names and metadata are read, never contents. Stops at the limits and says so."""
    base = resolve(root)
    if not base.is_dir():
        raise FileError(f"{base} is not a folder.", "not_folder")
    words = [w for w in name.lower().split() if w]
    exts = {("." + e.lower().lstrip(".")) for e in ext.replace(",", " ").split() if e}
    since = until = None
    today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
    if modified == "today":
        since = today.timestamp()
    elif modified == "yesterday":
        since, until = (today - timedelta(days=1)).timestamp(), today.timestamp()
    elif modified == "week":
        since = (today - timedelta(days=7)).timestamp()
    elif modified:
        try:
            day = datetime.strptime(modified, "%Y-%m-%d")
        except ValueError:
            raise FileError("Use today, yesterday, week or a date like 2026-10-01.", "bad_args")
        since, until = day.timestamp(), (day + timedelta(days=1)).timestamp()
    results, complete = [], True
    start = time.time()
    for f in _walk_files(base, time_budget=SEARCH_SECONDS, include_secrets=False):
        if cancelled():
            complete = False
            break
        n = f.name.lower()
        if words and not all(w in n for w in words):
            continue
        if exts and f.suffix.lower() not in exts:
            continue
        if since is not None:
            try:
                m = f.stat().st_mtime
            except OSError:
                continue
            if m < since or (until is not None and m >= until):
                continue
        results.append(_entry(f))
        if len(results) >= min(max_results, MAX_SEARCH_RESULTS):
            complete = False
            break
    if time.time() - start >= SEARCH_SECONDS:
        complete = False
    results.sort(key=lambda e: e.get("modified") or "", reverse=True)
    return {"root": str(base), "results": results, "complete": complete}


# ---------------------------------------------------------------- changes

def create_folder(parent: str, name: str) -> dict:
    base = resolve(parent)
    _check_name(name)
    target = base / name
    check_writable(target)
    if target.exists():
        raise FileError(f"{target} already exists.", "exists")
    target.mkdir()
    return {"created": str(target), "verified": target.is_dir()}


def _check_name(name: str) -> None:
    if not name or name in (".", "..") or any(c in name for c in '\\/:*?"<>|') or name.split(".")[0].lower() in _RESERVED or len(name) > 200:
        raise FileError("That is not a valid name for a file or folder.", "bad_name")


def copy(source: str, destination_folder: str, overwrite: bool = False) -> dict:
    src, dest_dir = resolve(source), resolve(destination_folder)
    if not dest_dir.is_dir():
        raise FileError(f"{dest_dir} is not a folder.", "not_folder")
    target = dest_dir / src.name
    check_writable(target)
    if src.is_dir() and _inside(dest_dir, src):
        raise FileError("A folder cannot be copied into itself.", "bad_args")
    if target.exists() and not overwrite:
        raise FileError(f"{target} already exists.", "exists")
    _check_space(dest_dir, _size(src))
    if src.is_dir():
        shutil.copytree(src, target, symlinks=True, dirs_exist_ok=overwrite)
    else:
        shutil.copy2(src, target)
    return {"copied": str(target), "verified": target.exists()}


def move(source: str, destination_folder: str) -> dict:
    src, dest_dir = resolve(source), resolve(destination_folder)
    check_writable(src)
    if not dest_dir.is_dir():
        raise FileError(f"{dest_dir} is not a folder.", "not_folder")
    target = dest_dir / src.name
    check_writable(target)
    if src.is_dir() and _inside(dest_dir, src):
        raise FileError("A folder cannot be moved into itself.", "bad_args")
    if target.exists():
        raise FileError(f"{target} already exists.", "exists")
    shutil.move(str(src), str(target))
    return {"moved": str(target), "verified": target.exists() and not src.exists()}


def rename(path: str, new_name: str) -> dict:
    src = resolve(path)
    check_writable(src)
    _check_name(new_name)
    target = src.with_name(new_name)
    if target.exists():
        raise FileError(f"{target} already exists.", "exists")
    src.rename(target)
    return {"renamed": str(target), "verified": target.exists()}


def delete(path: str) -> dict:
    """To the Recycle Bin (Windows' own delete with undo), never a permanent delete."""
    p = resolve(path)
    check_writable(p)

    class SHFILEOPSTRUCTW(ctypes.Structure):
        _fields_ = [("hwnd", ctypes.c_void_p), ("wFunc", ctypes.c_uint), ("pFrom", ctypes.c_wchar_p), ("pTo", ctypes.c_wchar_p),
                    ("fFlags", ctypes.c_ushort), ("fAnyOperationsAborted", ctypes.c_int), ("hNameMappings", ctypes.c_void_p),
                    ("lpszProgressTitle", ctypes.c_wchar_p)]
    FO_DELETE, FOF_ALLOWUNDO, FOF_NOCONFIRMATION, FOF_SILENT, FOF_NOERRORUI = 3, 0x40, 0x10, 0x4, 0x400
    op = SHFILEOPSTRUCTW(None, FO_DELETE, str(p) + "\0\0", None, FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI, 0, None, None)
    rc = ctypes.windll.shell32.SHFileOperationW(ctypes.byref(op))
    if rc != 0 or op.fAnyOperationsAborted:
        raise FileError(f"Windows could not move {p.name} to the Recycle Bin (code {rc}). It may be open in another program.", "locked")
    return {"recycled": str(p), "verified": not p.exists()}


def _size(p: Path) -> int:
    return p.stat().st_size if p.is_file() else sum(f.stat().st_size for f in _walk_files(p, time_budget=30))


def _check_space(folder: Path, needed: int) -> None:
    free = shutil.disk_usage(folder).free
    if needed > free - 50 * 1024 ** 2:
        raise FileError(f"Not enough space on {folder.anchor}: {needed // 1024 ** 2} MB needed, {free // 1024 ** 2} MB free.", "no_space")


def open_path(path: str) -> dict:
    """A folder opens in Explorer; a document opens in its usual app. Programs and scripts are never started."""
    p = resolve(path)
    if p.is_file() and p.suffix.lower() not in _OPENABLE:
        raise FileError(f"NeuroDesk does not open {p.suffix or 'this kind of'} files, because that could run a program. "
                        "Open it yourself at the PC if you trust it.", "not_allowed")
    os.startfile(str(p))  # noqa: S606 — folders and document types only (checked above)
    return {"opened": str(p)}


# ---------------------------------------------------------------- archives

def zip_folder(source: str, dest_folder: Optional[str] = None, name: Optional[str] = None,
               progress: Callable[[str], None] = lambda s: None, cancelled: Callable[[], bool] = lambda: False) -> dict:
    """ZIP of a folder (or one file) with its relative structure. Links and junctions are not followed, unreadable
    files are skipped and listed, the result is re-read and checked, and the original is never changed."""
    src = resolve(source)
    if src.is_dir():
        files = list(_walk_files(src, time_budget=120))
        if not files:
            raise FileError(f"{src.name} has no files to put in a ZIP.", "empty")
    else:
        files = [src]
    if len(files) > MAX_ZIP_FILES:
        raise FileError(f"{src.name} has more than {MAX_ZIP_FILES} files; choose a smaller folder.", "too_large")
    total = sum(f.stat().st_size for f in files)
    if total > MAX_ZIP_SOURCE:
        raise FileError(f"{src.name} is {total // 1024 ** 2} MB; the most NeuroDesk zips is {MAX_ZIP_SOURCE // 1024 ** 2} MB.", "too_large")
    out_dir = resolve(dest_folder) if dest_folder else Path(os.environ.get("TEMP") or Path.home()) / "NeuroDesk"
    out_dir.mkdir(parents=True, exist_ok=True)
    zip_name = (name or src.stem or src.name).strip()
    zip_name = zip_name if zip_name.lower().endswith(".zip") else zip_name + ".zip"
    _check_name(zip_name)
    target = out_dir / zip_name
    n = 1
    while target.exists():  # never overwrite an existing archive
        target = out_dir / f"{Path(zip_name).stem} ({n}).zip"
        n += 1
    check_writable(target)  # the new ZIP itself (a drive's top folder is fine; Windows' own folders are not)
    if src.is_dir() and _inside(target, src):
        raise FileError("Save the ZIP outside the folder being zipped.", "bad_args")
    _check_space(out_dir, total // 2)
    base = src.parent
    skipped, added, done_bytes, last = [], 0, 0, time.time()
    try:
        with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True) as z:
            for f in files:
                if cancelled():
                    raise FileError("Stopped before it finished.", "cancelled")
                arc = f.relative_to(base).as_posix()
                try:
                    z.write(f, arc)
                    added += 1
                    done_bytes += f.stat().st_size
                except (PermissionError, OSError) as exc:
                    skipped.append({"path": str(f), "reason": exc.strerror or "could not be read (open in another program?)"})
                if time.time() - last > 2:
                    progress(f"Zipping {src.name}: {added}/{len(files)} files ({done_bytes * 100 // max(total, 1)}%)")
                    last = time.time()
        verify = verify_zip(str(target))
    except FileError:
        target.unlink(missing_ok=True)
        raise
    except Exception:
        target.unlink(missing_ok=True)
        raise
    if not verify["ok"] or verify["entries"] != added:
        target.unlink(missing_ok=True)
        raise FileError("The ZIP did not check out after it was made, so it was discarded.", "verify_failed")
    return {"zip": str(target), "size": target.stat().st_size, "files": added, "skipped": skipped[:100], "skipped_count": len(skipped),
            "source": str(src), "verified": True, "sha256": checksum(target)}


def verify_zip(path: str) -> dict:
    p = resolve(path)
    try:
        with zipfile.ZipFile(p) as z:
            bad = z.testzip()
            names = z.namelist()
    except zipfile.BadZipFile:
        return {"ok": False, "error": "not a valid ZIP"}
    return {"ok": bad is None, "entries": len([n for n in names if not n.endswith("/")]), "bad_entry": bad}


def extract_zip(path: str, dest_folder: Optional[str] = None) -> dict:
    """Into a new folder next to the ZIP (or in dest_folder). Refuses entries that would land outside it
    ("zip slip"), absolute paths, and archives that would expand suspiciously large."""
    p = resolve(path)
    if p.suffix.lower() != ".zip":
        raise FileError("Only .zip archives can be extracted.", "bad_args")
    base = resolve(dest_folder) if dest_folder else p.parent
    target = base / p.stem
    n = 1
    while target.exists():
        target = base / f"{p.stem} ({n})"
        n += 1
    check_writable(target)
    with zipfile.ZipFile(p) as z:
        infos = z.infolist()
        total = sum(i.file_size for i in infos)
        if total > MAX_EXTRACT:
            raise FileError(f"It would expand to {total // 1024 ** 2} MB, more than NeuroDesk extracts.", "too_large")
        for i in infos:
            if i.compress_size and i.file_size / i.compress_size > MAX_RATIO and i.file_size > 50 * 1024 ** 2:
                raise FileError("This archive looks like a ZIP bomb (it expands far too much), so it was not extracted.", "unsafe")
            name = i.filename.replace("\\", "/")
            dest = (target / name).resolve()
            if name.startswith("/") or ":" in name or (dest != target.resolve() and not _inside(dest, target.resolve())):
                raise FileError(f"The archive contains an unsafe path ({i.filename}), so nothing was extracted.", "unsafe")
        _check_space(base, total)
        target.mkdir(parents=True)
        z.extractall(target)
    return {"extracted_to": str(target), "files": len([i for i in infos if not i.is_dir()]), "verified": target.is_dir()}


# ---------------------------------------------------------------- sending to the chat

def upload(path: str, backend_url: str, token: str, command_id: Optional[int] = None) -> dict:
    """Uploads one file to the NeuroDesk server for the chat. Only ever called for a file the user asked to send."""
    import requests

    p = resolve(path)
    if not p.is_file():
        raise FileError(f"{p.name} is not a file (send a folder as a ZIP).", "not_file")
    size = p.stat().st_size
    if size > MAX_UPLOAD:
        raise FileError(f"{p.name} is {size // 1024 ** 2} MB; the most that can be sent in the chat is {MAX_UPLOAD // 1024 ** 2} MB. "
                        "Zip it or send a smaller file.", "too_large")
    digest = checksum(p)
    with open(p, "rb") as f:
        r = requests.post(f"{backend_url.rstrip('/')}/files/upload", headers={"Authorization": f"Bearer {token}"},
                          files={"file": (p.name, f, "application/octet-stream")},
                          data={"command_id": str(command_id or 0), "sha256": digest}, timeout=600)
    if r.status_code != 200:
        raise FileError(f"The upload failed (server said {r.status_code}). Nothing was sent.", "upload_failed")
    data = r.json()
    if data.get("size") != size or (data.get("sha256") and data["sha256"] != digest):
        raise FileError("The upload arrived damaged, so it was not sent.", "upload_failed")
    return {"file_id": data["file_id"], "name": p.name, "size": size, "sha256": digest, "path": str(p)}
