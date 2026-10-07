"""
Start the NeuroDesk Python Automation Agent on port 8002.
Run with: python run_agent.py
"""
import uvicorn

if __name__ == "__main__":
    print("Starting NeuroDesk Python Automation Agent on http://localhost:8002")
    uvicorn.run("agent.main:app", host="127.0.0.1", port=8002, reload=False)
