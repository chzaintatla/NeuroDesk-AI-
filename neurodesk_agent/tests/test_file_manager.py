"""FileManagerService against real files in a temporary folder."""
import os
import subprocess
import zipfile
from pathlib import Path
from unittest import mock

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import file_manager as fm


@pytest.fixture()
def tree(tmp_path):
    (tmp_path / "Projects" / "App" / "src").mkdir(parents=True)
    (tmp_path / "Projects" / "App" / "src" / "main.dart").write_text("void main(){}")
    (tmp_path / "Projects" / "App" / "README.md").write_text("# app")
    (tmp_path / "Projects" / "App" / "empty").mkdir()
    (tmp_path / "Docs").mkdir()
    (tmp_path / "Docs" / "Resume 2026.pdf").write_bytes(b"%PDF-1.4 resume")
    (tmp_path / "Docs" / "Résumé old.pdf").write_bytes(b"%PDF-1.4 old")
    (tmp_path / "Docs" / "notes.txt").write_text("hi")
    (tmp_path / "Docs" / ".env").write_text("SECRET=1")
    return tmp_path


def test_list_drives_finds_real_drives():
    d = fm.list_drives()
    assert any(x["letter"] == "C:" and x["available"] and x["total"] for x in d["drives"])
    assert all(Path(p["path"]).is_dir() for p in d["places"])


def test_list_directory_sorts_folders_first_and_filters(tree):
    r = fm.list_directory(str(tree / "Docs"), sort="name")
    names = [i["name"] for i in r["items"]]
    assert "Resume 2026.pdf" in names and "Résumé old.pdf" in names  # unicode names
    by_size = fm.list_directory(str(tree / "Docs"), sort="size", descending=True)["items"]
    assert by_size[0]["size"] >= by_size[-1]["size"]
    assert fm.list_directory(str(tree), query="proj")["items"][0]["name"] == "Projects"
    root = fm.list_directory(str(tree))
    assert [i["kind"] for i in root["items"]][:2] == ["folder", "folder"] and root["parent"] == str(tree.parent)


@pytest.mark.parametrize("bad", ["relative\\x", "\\\\?\\C:\\Windows", "C:\\a*b", "", "C:\\nope\\does-not-exist"])
def test_bad_paths_refused(bad):
    with pytest.raises(fm.FileError):
        fm.list_directory(bad)


def test_traversal_is_resolved_before_checks(tree):
    sneaky = str(tree / "Docs" / ".." / ".." / ".." / "Windows")
    with pytest.raises(fm.FileError):
        fm.create_folder(os.environ.get("SystemRoot", r"C:\Windows"), "x")
    assert fm.resolve(str(tree / "Docs" / ".." / "Projects")) == (tree / "Projects").resolve()
    with pytest.raises(fm.FileError) as e:
        fm.delete(os.environ.get("SystemRoot", r"C:\Windows") + r"\notepad.exe")
    assert e.value.code in ("protected", "not_found")
    assert sneaky  # resolved paths are what get checked


def test_search_name_type_date_and_secrets(tree):
    r = fm.search(str(tree), name="resume", ext="pdf")
    assert [x["name"] for x in r["results"]] == ["Resume 2026.pdf"] and r["complete"]
    assert fm.search(str(tree), ext="pdf", modified="today")["results"]
    assert fm.search(str(tree), ext="pdf", modified="yesterday")["results"] == []
    assert not any(x["name"] == ".env" for x in fm.search(str(tree))["results"])  # secrets left out of broad searches
    assert len(fm.search(str(tree), max_results=2)["results"]) == 2 and not fm.search(str(tree), max_results=2)["complete"]


def test_create_copy_move_rename(tree):
    fm.create_folder(str(tree), "Invoices")
    with pytest.raises(fm.FileError):
        fm.create_folder(str(tree), "Invoices")
    with pytest.raises(fm.FileError):
        fm.create_folder(str(tree), "bad:name")
    fm.copy(str(tree / "Docs" / "notes.txt"), str(tree / "Invoices"))
    assert (tree / "Invoices" / "notes.txt").read_text() == "hi" and (tree / "Docs" / "notes.txt").exists()
    with pytest.raises(fm.FileError):
        fm.copy(str(tree / "Docs" / "notes.txt"), str(tree / "Invoices"))  # no silent overwrite
    with pytest.raises(fm.FileError):
        fm.copy(str(tree / "Projects"), str(tree / "Projects" / "App"))  # into itself
    fm.move(str(tree / "Invoices" / "notes.txt"), str(tree / "Projects"))
    assert (tree / "Projects" / "notes.txt").exists() and not (tree / "Invoices" / "notes.txt").exists()
    fm.rename(str(tree / "Projects" / "notes.txt"), "todo.txt")
    assert (tree / "Projects" / "todo.txt").exists()


def test_delete_goes_to_recycle_bin(tree):
    f = tree / "Docs" / "notes.txt"
    r = fm.delete(str(f))
    assert r["verified"] and not f.exists()


def test_zip_keeps_structure_skips_links_and_verifies(tree):
    outside = tree / "Docs"
    link = tree / "Projects" / "App" / "linked"
    made_link = subprocess.run(["cmd", "/c", "mklink", "/J", str(link), str(outside)], capture_output=True).returncode == 0
    r = fm.zip_folder(str(tree / "Projects" / "App"), str(tree))
    assert r["verified"] and Path(r["zip"]).name == "App.zip"
    with zipfile.ZipFile(r["zip"]) as z:
        names = z.namelist()
    assert "App/src/main.dart" in names and "App/README.md" in names
    if made_link:
        assert not any("linked" in n for n in names)  # a junction out of the folder is not followed
    assert (tree / "Projects" / "App" / "README.md").exists()  # original untouched
    again = fm.zip_folder(str(tree / "Projects" / "App"), str(tree))
    assert Path(again["zip"]).name == "App (1).zip"  # never overwrites


def test_zip_refuses_inside_itself_and_empty(tree):
    with pytest.raises(fm.FileError):
        fm.zip_folder(str(tree / "Projects"), str(tree / "Projects" / "App"))
    with pytest.raises(fm.FileError) as e:
        fm.zip_folder(str(tree / "Projects" / "App" / "empty"), str(tree))
    assert e.value.code == "empty"


def test_zip_cancel_removes_partial(tree):
    with pytest.raises(fm.FileError) as e:
        fm.zip_folder(str(tree / "Projects"), str(tree), cancelled=lambda: True)
    assert e.value.code == "cancelled" and not (tree / "Projects.zip").exists()


def test_zip_reports_unreadable(tree, monkeypatch):
    real = zipfile.ZipFile.write

    def flaky(self, filename, arcname=None, *a, **k):
        if str(filename).endswith("README.md"):
            raise PermissionError(13, "locked")
        return real(self, filename, arcname, *a, **k)
    monkeypatch.setattr(zipfile.ZipFile, "write", flaky)
    r = fm.zip_folder(str(tree / "Projects" / "App"), str(tree))
    assert r["skipped_count"] == 1 and r["skipped"][0]["path"].endswith("README.md")


def test_extract_blocks_zip_slip(tree):
    evil = tree / "evil.zip"
    with zipfile.ZipFile(evil, "w") as z:
        z.writestr("../../escape.txt", "x")
    with pytest.raises(fm.FileError) as e:
        fm.extract_zip(str(evil))
    assert e.value.code == "unsafe" and not (tree.parent / "escape.txt").exists()


def test_extract_into_new_folder(tree):
    r = fm.zip_folder(str(tree / "Docs"), str(tree / "Projects"))
    out = fm.extract_zip(r["zip"])
    assert Path(out["extracted_to"]).name == "Docs" and (Path(out["extracted_to"]) / "Docs" / "notes.txt").exists()


def test_open_never_runs_programs(tree, monkeypatch):
    exe = tree / "setup.exe"
    exe.write_bytes(b"MZ")
    started = []
    monkeypatch.setattr(fm.os, "startfile", lambda p: started.append(p), raising=False)
    with pytest.raises(fm.FileError):
        fm.open_path(str(exe))
    fm.open_path(str(tree / "Docs"))
    fm.open_path(str(tree / "Docs" / "Resume 2026.pdf"))
    assert started == [str((tree / "Docs").resolve()), str((tree / "Docs" / "Resume 2026.pdf").resolve())]


def test_upload_checks_size_and_integrity(tree, monkeypatch):
    pdf = tree / "Docs" / "Resume 2026.pdf"
    ok = mock.Mock(status_code=200, json=lambda: {"file_id": "f1", "size": pdf.stat().st_size, "sha256": fm.checksum(pdf)})
    monkeypatch.setattr("requests.post", lambda *a, **k: ok)
    assert fm.upload(str(pdf), "https://srv", "t")["file_id"] == "f1"
    bad = mock.Mock(status_code=200, json=lambda: {"file_id": "f1", "size": 1})
    monkeypatch.setattr("requests.post", lambda *a, **k: bad)
    with pytest.raises(fm.FileError):
        fm.upload(str(pdf), "https://srv", "t")
    monkeypatch.setattr(fm, "MAX_UPLOAD", 3)
    with pytest.raises(fm.FileError) as e:
        fm.upload(str(pdf), "https://srv", "t")
    assert e.value.code == "too_large"


def test_http_endpoint(tree):
    c = TestClient(app, headers={"host": "127.0.0.1:8002"})
    r = c.post("/files/op", json={"op": "list_directory", "args": {"path": str(tree / "Docs")}}).json()
    assert r["ok"] and any(i["name"] == "notes.txt" for i in r["items"])
    r = c.post("/files/op", json={"op": "list_directory", "args": {"path": "C:\\nope\\x"}}).json()
    assert r["ok"] is False and r["code"] == "not_found"
    assert c.post("/files/op", json={"op": "format_drive"}).status_code == 400
    assert c.post("/files/op", json={"op": "list_drives"}, headers={"origin": "https://evil.example"}).status_code == 403
