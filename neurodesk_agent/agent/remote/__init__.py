"""Full remote desktop: the PC's real screen on the paired phone, with mouse, keyboard, window and app control.

    remote_server        local API for the desktop app + the signalling socket to the server
    session_manager      one session's life: approval, events, confirmations, end
    permission_manager   the Yes/No question and the banner, shown by the agent itself
    security             what an event may contain, and which ones need a confirmation
    control_lock         who drives the PC: the user, the AI, or both with the user first
    video_streamer       WebRTC video (H.264) that adapts to the network
    screen_capture       pictures of one monitor
    input_controller     -> mouse_controller, keyboard_controller
    window_manager, application_manager, browser_controller
    platform_adapter     the OS interface; windows_adapter and posix_adapter implement it

The older browser-only view (agent/services/remote_view.py) is separate and only one of the two runs at a time.
See docs/remote-desktop/README.md."""
