"""
PyInstaller entry point for NeuroDeskAgent.exe — runs the Agent API (8002) and
Session Worker (8003) together. See agent/launcher.py.

`NeuroDeskAgent.exe --mcp-approve` instead runs the small MCP server Claude Code uses to ask the user for
permission (agent/mcp_approve.py), so the installed agent needs no separate Python.

Also runnable directly for testing the installed layout: python run_installed_agent.py
"""
import sys

if __name__ == "__main__":
    if "--mcp-approve" in sys.argv:
        from agent.mcp_approve import main as mcp_main
        mcp_main()
    else:
        from agent.launcher import main
        main()
