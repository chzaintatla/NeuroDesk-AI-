"""Files for web forms: what the agent checks on the PC before anything is handed to a page."""
import base64

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import form_files as ff
from agent.services import mail_bridge


def test_pc_file_checks(tmp_path):
    pdf = tmp_path / "CV.pdf"
    pdf.write_bytes(b"%PDF-1.4 hello")
    info = ff.inspect_pc_file(str(pdf))
    assert info["name"] == "CV.pdf" and info["size"] == 14 and info["mime"] == "application/pdf"
    with pytest.raises(ff.FormFileError) as e:
        ff.inspect_pc_file("CV.pdf")
    assert e.value.code == "bad_path"  # relative paths are never guessed
    assert pytest.raises(ff.FormFileError, ff.inspect_pc_file, str(tmp_path)).value.code == "is_folder"  # a folder is never uploaded
    assert pytest.raises(ff.FormFileError, ff.inspect_pc_file, str(tmp_path / "missing.pdf")).value.code == "not_found"
    exe = tmp_path / "setup.exe"
    exe.write_bytes(b"MZ\x90")
    assert pytest.raises(ff.FormFileError, ff.inspect_pc_file, str(exe)).value.code == "bad_type"
    fake = tmp_path / "invoice.pdf"
    fake.write_bytes(b"MZ\x90\x00 this is really a program")
    assert pytest.raises(ff.FormFileError, ff.inspect_pc_file, str(fake)).value.code == "bad_content"  # renamed program
    big = tmp_path / "big.pdf"
    big.write_bytes(b"%PDF" + b"0" * (ff.MAX_FILE_BYTES + 1))
    assert pytest.raises(ff.FormFileError, ff.inspect_pc_file, str(big)).value.code == "too_large"


def test_the_forms_own_accept_rule():
    assert ff.check_accept("a.pdf", "application/pdf", ".pdf") and ff.check_accept("a.png", "image/png", "image/*")
    assert ff.check_accept("a.pdf", "application/pdf", "application/pdf,.doc")
    assert not ff.check_accept("a.docx", "application/x", ".pdf") and ff.check_accept("a.docx", "application/x", "")


def test_load_returns_exactly_that_file(tmp_path):
    f = tmp_path / "CV.pdf"
    f.write_bytes(b"%PDF-1.4 data")
    got = ff.load({"kind": "pc", "path": str(f)})
    assert base64.b64decode(got["b64"]) == b"%PDF-1.4 data" and got["name"] == "CV.pdf"
    with pytest.raises(ff.FormFileError):
        ff.load({"kind": "chat", "file_id": "../../etc/passwd"}, "https://srv", "t")
    with pytest.raises(ff.FormFileError):
        ff.load({"kind": "url", "path": "http://x"})


def test_endpoint_checks_and_relays_files(tmp_path, monkeypatch):
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    pdf = tmp_path / "CV.pdf"
    pdf.write_bytes(b"%PDF-1.4 hello")
    ok = client.post("/browser/op", json={"op": "file_check", "args": {"path": str(pdf)}}).json()
    assert ok["ok"] and ok["name"] == "CV.pdf"
    assert client.post("/browser/op", json={"op": "file_check", "args": {"path": str(tmp_path)}}).json()["code"] == "is_folder"
    seen = []

    async def fake(install_id, op, args, timeout=60):
        seen.append((op, args))
        return {"ok": True, "files": [{"name": f["name"], "size": len(base64.b64decode(f["b64"]))} for f in args["files"]]}
    monkeypatch.setattr(mail_bridge.bridge, "request", fake)
    body = {"op": "form_attach", "install_id": "i1", "args": {"key": "cv", "sources": [{"kind": "pc", "path": str(pdf)}], "accept": ".pdf"}}
    r = client.post("/browser/op", json=body).json()
    assert r["ok"] and seen[0][0] == "form_attach" and seen[0][1]["files"][0]["name"] == "CV.pdf" and r["sent"][0]["size"] == 14
    # a file the form does not accept is refused before it reaches the page
    body["args"]["accept"] = ".png"
    r = client.post("/browser/op", json=body).json()
    assert r["code"] == "not_accepted" and len(seen) == 1
    # a missing file is refused too
    body["args"] = {"key": "cv", "sources": [{"kind": "pc", "path": str(tmp_path / "nope.pdf")}]}
    assert client.post("/browser/op", json=body).json()["code"] == "not_found"


def test_document_search_is_by_name_in_authorized_folders_only(tmp_path):
    docs, other = tmp_path / "Documents", tmp_path / "Other"
    (docs / "jobs" / "deep" / "deeper" / "deepest").mkdir(parents=True)
    other.mkdir()
    (docs / "Zain_CV_2026.pdf").write_bytes(b"%PDF-1.4 a")
    (docs / "jobs" / "resume old.docx").write_bytes(b"PK x")
    (docs / "jobs" / "deep" / "deeper" / "deepest" / "cv.pdf").write_bytes(b"%PDF-1.4")  # deeper than the search goes
    (docs / "notes.pdf").write_bytes(b"%PDF-1.4 n")                                         # not a CV by name
    (docs / "cv-tool.exe").write_bytes(b"MZ")                                               # not a document
    (other / "CV.pdf").write_bytes(b"%PDF-1.4 o")                                           # outside the given folders
    r = ff.find_documents("cv", roots=[docs])
    assert sorted(c["name"] for c in r["candidates"]) == ["Zain_CV_2026.pdf", "resume old.docx"] and r["searched"] == [str(docs)]
    assert ff.find_documents("transcript", roots=[docs])["candidates"] == []
    with pytest.raises(ff.FormFileError):
        ff.find_documents("passport", roots=[docs])
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    assert client.post("/browser/op", json={"op": "file_find", "args": {"doc_type": "nonsense"}}).json()["code"] == "bad_args"
