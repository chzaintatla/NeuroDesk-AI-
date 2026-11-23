"""
NeuroDesk Agent Service — installs and runs the agent as a real Windows
Service (Session 0, starts with Windows, survives logoff), as opposed to the
plain `python run_agent.py` process used for development.

This process owns everything that doesn't need a desktop: the WebSocket
connection to the backend, the task queue, the permission engine, and system
monitoring. Anything GUI-dependent (PyAutoGUI) is forwarded to the separate
Session Worker process — see agent/tools/gui_tool.py for why.

Usage (run as Administrator):
    python run_service.py install     # register the service
    python run_service.py start       # start it
    python run_service.py stop
    python run_service.py remove      # unregister
    python run_service.py debug       # run in the foreground for testing,
                                       # without installing as a service
"""
import threading

import servicemanager
import win32event
import win32service
import win32serviceutil

from agent.service import session_worker_autostart


class NeuroDeskAgentService(win32serviceutil.ServiceFramework):
    _svc_name_ = "NeuroDeskAgentService"
    _svc_display_name_ = "NeuroDesk Ai Agent"
    _svc_description_ = (
        "Runs the NeuroDesk Ai automation agent in the background, connected "
        "to the NeuroDesk backend. Starts with Windows so the agent keeps "
        "working even when the NeuroDesk desktop app is closed."
    )

    def __init__(self, args):
        super().__init__(args)
        self._stop_event = win32event.CreateEvent(None, 0, 0, None)
        self._server = None
        self._server_thread = None

    def SvcStop(self):
        self.ReportServiceStatus(win32service.SERVICE_STOP_PENDING)
        if self._server is not None:
            self._server.should_exit = True
        win32event.SetEvent(self._stop_event)

    def SvcDoRun(self):
        servicemanager.LogMsg(
            servicemanager.EVENTLOG_INFORMATION_TYPE,
            servicemanager.PYS_SERVICE_STARTED,
            (self._svc_name_, ""),
        )
        self._run()

    def _run(self):
        # Get the Session Worker available for GUI-dependent tasks — see
        # session_worker_autostart.py for why this needs two mechanisms.
        try:
            session_worker_autostart.ensure_logon_task_registered()
            session_worker_autostart.try_launch_in_active_session()
        except Exception:
            pass  # GUI automation degrades gracefully without this; never block startup on it

        import uvicorn
        from agent.main import app

        config = uvicorn.Config(app, host="127.0.0.1", port=8002, log_level="info")
        self._server = uvicorn.Server(config)

        self._server_thread = threading.Thread(target=self._server.run, daemon=True)
        self._server_thread.start()

        # Block until SvcStop signals us, then let the server thread drain.
        win32event.WaitForSingleObject(self._stop_event, win32event.INFINITE)
        if self._server_thread.is_alive():
            self._server_thread.join(timeout=10)


if __name__ == "__main__":
    win32serviceutil.HandleCommandLine(NeuroDeskAgentService)
