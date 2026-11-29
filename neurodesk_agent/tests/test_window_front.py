from agent.services import window_front as wf


def test_tasks_that_open_something_are_followed():
    for plan in (
        {"agent_type": "browser_open"},
        {"agent_type": "app_op", "op": "launch"},
        {"agent_type": "file_op", "op": "open"},
        {"agent_type": "powershell", "powershell_command": 'Start-Process explorer.exe "$env:USERPROFILE\\Downloads"'},
        {"step_details": [{"powershell_command": "Invoke-Item -LiteralPath $t"}]},
    ):
        assert wf.opens_something(plan), plan


def test_other_tasks_are_left_alone():
    for plan in (
        {"agent_type": "media_action"},
        {"agent_type": "file_op", "op": "search"},
        {"agent_type": "powershell", "powershell_command": "Get-StartApps; Start-Sleep -Seconds 1"},
    ):
        assert not wf.opens_something(plan), plan


def test_new_window_is_brought_forward_and_a_changing_title_elsewhere_is_not(monkeypatch):
    old = {"hwnd": 1, "pid": 1, "title": "spinner 2"}
    new = {"hwnd": 2, "pid": 2, "title": "Downloads - File Explorer"}
    fronted = []
    monkeypatch.setattr(wf.inv, "app_windows", lambda: [new, old])
    monkeypatch.setattr(wf.inv, "bring_to_front", fronted.append)
    monkeypatch.setattr(wf, "_program", lambda w: "windowsterminal")
    wf._watch({1: "spinner 1"}, wf.BROWSERS, set(), wait_s=1.2)
    assert fronted == [2]
