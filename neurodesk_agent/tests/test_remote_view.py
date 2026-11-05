import pytest
from agent.services import remote_view

def test_stream_session_lifecycle():
    # Start session
    res = remote_view.start_stream_session("test_session_123", hwnd=0, target_name="test_browser")
    assert res["ok"] is True
    assert res["session_id"] == "test_session_123"
    assert res["banner_active"] is True
    
    # Check status
    st = remote_view.stream_status()
    assert st["active"] is True
    assert st["session_id"] == "test_session_123"
    assert st["banner_active"] is True
    
    # Stop session
    stop_res = remote_view.stop_stream_session("test_session_123")
    assert stop_res["ok"] is True
    assert stop_res["active"] is False
    
    # Check status after stop
    st2 = remote_view.stream_status()
    assert st2["active"] is False
    assert st2["session_id"] is None

def test_input_injection_validation():
    # Test unknown action handling
    res = remote_view.inject_input(0, "unknown_action")
    assert res["ok"] is False
    
    # Test with mock/zero hwnd (should return invalid window or handled)
    res2 = remote_view.inject_input(0, "tap", 0.5, 0.5)
    assert res2["ok"] is False or res2.get("action") == "tap"

def test_mobile_mode_toggle():
    res = remote_view.set_mobile_mode(0, enabled=True, width=420)
    # Zero hwnd returns invalid window cleanly
    assert res["ok"] is False or res["mode"] == "mobile"
