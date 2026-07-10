import os
import shutil
from pathlib import Path


def search_file(name: str, root: str = None) -> dict:
    root = root or str(Path.home())
    found = []
    try:
        for dirpath, _, filenames in os.walk(root):
            for fn in filenames:
                if name.lower() in fn.lower():
                    found.append(os.path.join(dirpath, fn))
                if len(found) >= 20:
                    break
            if len(found) >= 20:
                break
    except PermissionError:
        pass
    return {"found": found, "count": len(found)}


def create_file(path: str, content: str = "") -> dict:
    try:
        p = Path(path)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8")
        return {"created": str(p)}
    except Exception as e:
        return {"error": str(e)}


def delete_file(path: str) -> dict:
    try:
        p = Path(path)
        if p.is_file():
            p.unlink()
        elif p.is_dir():
            shutil.rmtree(str(p))
        else:
            return {"error": "Path not found"}
        return {"deleted": str(p)}
    except Exception as e:
        return {"error": str(e)}


def move_file(src: str, dst: str) -> dict:
    try:
        shutil.move(src, dst)
        return {"moved": {"from": src, "to": dst}}
    except Exception as e:
        return {"error": str(e)}


def rename_file(path: str, new_name: str) -> dict:
    try:
        p = Path(path)
        new_path = p.parent / new_name
        p.rename(new_path)
        return {"renamed": {"from": str(p), "to": str(new_path)}}
    except Exception as e:
        return {"error": str(e)}


def list_directory(path: str = None) -> dict:
    path = path or str(Path.home() / "Desktop")
    try:
        items = list(Path(path).iterdir())
        return {
            "path": path,
            "items": [{"name": i.name, "type": "dir" if i.is_dir() else "file"} for i in items[:50]],
        }
    except Exception as e:
        return {"error": str(e)}
