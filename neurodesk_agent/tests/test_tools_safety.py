"""The agent's tools must never let a name or URL turn into a second PowerShell command."""
from unittest import mock

from agent.tools import _ps, application_tool, browser_tool


def _capture():
    calls = []
    return calls, mock.patch.object(_ps.subprocess, "run", side_effect=lambda args, **k: calls.append(args[-1]) or mock.Mock(returncode=0, stdout="", stderr=""))


def test_quote_escapes_single_quotes():
    assert _ps.q("a'b") == "'a''b'"


def test_app_name_cannot_inject():
    calls, patch = _capture()
    with patch:
        application_tool.open_app('notepad"; Remove-Item C:/x; "')
    assert calls == ["Start-Process 'notepad\"; Remove-Item C:/x; \"'"]


def test_app_name_with_quote_stays_literal():
    calls, patch = _capture()
    with patch:
        application_tool.close_app("x'; calc; '")
    assert calls[0].startswith("Stop-Process -Name 'x''; calc; '''")


def test_open_website_refuses_non_web():
    calls, patch = _capture()
    with patch:
        assert browser_tool.open_website("file:///C:/Windows/System32/calc.exe")["status"] == "error"
        assert browser_tool.open_website("https://example.com/a b")["status"] == "error"
        browser_tool.open_website("example.com")
    assert calls == ["Start-Process 'https://example.com'"]


def test_unknown_browser_refused():
    calls, patch = _capture()
    with patch:
        assert browser_tool.open_browser("evil & calc")["status"] == "error"
    assert calls == []


def test_download_requires_web_url():
    calls, patch = _capture()
    with patch:
        assert browser_tool.download_file(r"C:\secret.txt")["status"] == "error"
        browser_tool.download_file("https://example.com/f.zip", r"C:\Users\me\it's.zip")
    assert calls == [r"Invoke-WebRequest -Uri 'https://example.com/f.zip' -OutFile 'C:\Users\me\it''s.zip'"]
