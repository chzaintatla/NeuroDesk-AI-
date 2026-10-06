"""
Start the NeuroDesk Session Worker on port 8003.

This must run inside a logged-in user's interactive desktop session, never as
a Windows Service — see agent/session/session_worker.py for why. Normally
launched automatically (a per-user logon Scheduled Task registered by
agent/service/session_worker_autostart.py), but can be run by hand too:

    python run_session_worker.py
"""
import uvicorn

if __name__ == "__main__":
    print("Starting NeuroDesk Session Worker on http://127.0.0.1:8003")
    uvicorn.run("agent.session.session_worker:app", host="127.0.0.1", port=8003, reload=False)
