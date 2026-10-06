"""
PyInstaller entry point for NeuroDeskAgent.exe — runs the Agent API (8002) and
Session Worker (8003) together. See agent/launcher.py.

Also runnable directly for testing the installed layout: python run_installed_agent.py
"""
from agent.launcher import main

if __name__ == "__main__":
    main()
