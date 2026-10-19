"""Files for web forms: a file on this PC (a path the user gave or picked) or a file the user sent in the chat
(downloaded from the NeuroDesk server with the user's sign-in). The path is opened here, on the PC, never on the
server. One exact file per request: folders are refused, nothing is substituted."""
import base64
import mimetypes
import os
from pathlib import Path
from typing import Optional

import requests

MAX_FILE_BYTES = 10 * 1024 * 1024
MAX_FILES = 5
ALLOWED_EXT = {".pdf", ".doc", ".docx", ".txt", ".rtf", ".odt", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".csv", ".xlsx", ".xls", ".pptx", ".zip"}


class FormFileError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


def _mime(name: str) -> str:
    return mimetypes.guess_type(name)[0] or "application/octet-stream"


def _sniff(head: bytes, ext: str) -> Optional[str]:
    """Whether the file's first bytes fit its extension (a renamed .exe is refused)."""
    if head.startswith(b"MZ"):
        return "a Windows program"
    magic = {".pdf": b"%PDF", ".png": b"\x89PNG", ".zip": b"PK", ".docx": b"PK", ".xlsx": b"PK", ".pptx": b"PK", ".odt": b"PK", ".gif": b"GIF8"}
    want = magic.get(ext)
    if want and not head.startswith(want):
        return f"not a real {ext} file"
    if ext in (".jpg", ".jpeg") and not head.startswith(b"\xff\xd8"):
        return "not a real JPEG image"
    return None


def check_accept(name: str, mime: str, accept: str) -> bool:
    """The form's own accept="…" rule (.pdf, application/pdf, image/*)."""
    if not accept:
        return True
    ext = Path(name).suffix.lower()
    for rule in [r.strip().lower() for r in accept.split(",") if r.strip()]:
        if rule.startswith(".") and rule == ext:
            return True
        if rule.endswith("/*") and mime.startswith(rule[:-1]):
            return True
        if rule == mime:
            return True
    return False


def inspect_pc_file(path: str) -> dict:
    p = Path(path or "")
    if not p.is_absolute():
        raise FormFileError("bad_path", "Give the file's full path on the PC, e.g. C:\\Users\\you\\Documents\\CV.pdf.")
    if p.is_dir():
        raise FormFileError("is_folder", "That is a folder; choose one file.")
    if not p.is_file():
        raise FormFileError("not_found", f"{path} does not exist on this PC.")
    ext = p.suffix.lower()
    if ext not in ALLOWED_EXT:
        raise FormFileError("bad_type", f"{ext or 'files without an extension'} cannot be attached to forms by NeuroDesk.")
    size = p.stat().st_size
    if size > MAX_FILE_BYTES:
        raise FormFileError("too_large", f"{p.name} is {size // (1024 * 1024)} MB; the limit is {MAX_FILE_BYTES // (1024 * 1024)} MB.")
    try:
        with open(p, "rb") as f:
            head = f.read(16)
    except OSError:
        raise FormFileError("not_readable", f"{p.name} cannot be read (it may be open in another program or protected).")
    bad = _sniff(head, ext)
    if bad:
        raise FormFileError("bad_content", f"{p.name} is {bad}, so it is not attached.")
    return {"ok": True, "name": p.name, "size": size, "mime": _mime(p.name), "path": str(p)}


def load(source: dict, backend_url: str = "", token: str = "") -> dict:
    """{kind: "pc", path} or {kind: "chat", file_id} → {name, mime, size, b64}."""
    kind = source.get("kind")
    if kind == "pc":
        info = inspect_pc_file(str(source.get("path") or ""))
        data = Path(info["path"]).read_bytes()
        return {"name": info["name"], "mime": info["mime"], "size": len(data), "b64": base64.b64encode(data).decode()}
    if kind == "chat":
        fid = str(source.get("file_id") or "")
        if not backend_url or not token or not fid.replace("-", "").isalnum():
            raise FormFileError("bad_args", "That chat file cannot be fetched.")
        try:
            r = requests.get(f"{backend_url.rstrip('/')}/files/{fid}", headers={"Authorization": f"Bearer {token}"}, timeout=60, stream=True)
        except requests.RequestException as exc:
            raise FormFileError("network", f"The file could not be downloaded from NeuroDesk: {exc}")
        if r.status_code != 200:
            raise FormFileError("not_found", "That chat file is not available any more (files are kept for a limited time).")
        data = b""
        for chunk in r.iter_content(256 * 1024):
            data += chunk
            if len(data) > MAX_FILE_BYTES:
                raise FormFileError("too_large", f"The file is larger than {MAX_FILE_BYTES // (1024 * 1024)} MB.")
        name = os.path.basename(str(source.get("name") or "file"))
        cd = r.headers.get("content-disposition", "")
        if "filename=" in cd:
            name = os.path.basename(cd.split("filename=")[-1].strip('"; '))
        ext = Path(name).suffix.lower()
        if ext not in ALLOWED_EXT:
            raise FormFileError("bad_type", f"{ext or 'files without an extension'} cannot be attached to forms by NeuroDesk.")
        bad = _sniff(data[:16], ext)
        if bad:
            raise FormFileError("bad_content", f"{name} is {bad}, so it is not attached.")
        return {"name": name, "mime": _mime(name), "size": len(data), "b64": base64.b64encode(data).decode()}
    raise FormFileError("bad_args", "Unknown file source.")


# ---------------------------------------------------------------- finding a document (only authorized folders)

_DOC_WORDS = {
    "cv": r"(?<![a-z])(cv|resume|r[eé]sum[eé]|curriculum)(?![a-z])", "cover_letter": r"cover[\s_-]*letter|motivation", "transcript": r"transcript|marksheet|grades?",
    "certificate": r"certificat|diploma|degree", "id": None,
}
_DOC_EXT = {".pdf", ".doc", ".docx", ".odt", ".rtf", ".txt", ".png", ".jpg", ".jpeg"}
_SKIP_DIRS = {"node_modules", ".git", "appdata", "$recycle.bin", "venv", ".venv", "__pycache__", "site-packages"}


def search_roots() -> list:
    """The only places NeuroDesk looks for a document: the user's Documents, Desktop and Downloads."""
    home = Path(os.environ.get("USERPROFILE") or Path.home())
    return [home / n for n in ("Documents", "Desktop", "Downloads") if (home / n).is_dir()]


def find_documents(doc_type: str, roots: Optional[list] = None, limit: int = 10, max_depth: int = 3) -> dict:
    """Candidate files by name only (contents are never read), newest first. NeuroDesk shows them and the user picks."""
    import re
    import time
    pattern = _DOC_WORDS.get(doc_type)
    if pattern is None:
        raise FormFileError("bad_args", "Say which document: CV, cover letter, transcript or certificate.")
    rx = re.compile(pattern, re.I)
    found, scanned, end = [], 0, time.time() + 15
    for root in (roots if roots is not None else search_roots()):
        base = Path(root)
        for dirpath, dirs, files in os.walk(base):
            depth = len(Path(dirpath).relative_to(base).parts)
            dirs[:] = [d for d in dirs if d.lower() not in _SKIP_DIRS and not d.startswith(".")] if depth < max_depth else []
            for name in files:
                scanned += 1
                p = Path(dirpath) / name
                if p.suffix.lower() not in _DOC_EXT or not rx.search(p.stem):
                    continue
                try:
                    st = p.stat()
                except OSError:
                    continue
                if st.st_size > MAX_FILE_BYTES or p.suffix.lower() not in ALLOWED_EXT:
                    continue
                found.append({"name": name, "path": str(p), "size": st.st_size, "modified": st.st_mtime})
            if time.time() > end:
                break
    found.sort(key=lambda x: -x["modified"])
    from datetime import datetime
    for f in found:
        f["modified"] = datetime.fromtimestamp(f["modified"]).strftime("%Y-%m-%d")
    return {"ok": True, "doc_type": doc_type, "candidates": found[:limit], "total": len(found), "searched": [str(r) for r in (roots if roots is not None else search_roots())], "scanned": scanned}
