# NeuroDesk AI

NeuroDesk AI is an AI-powered desktop automation platform. Control a Windows PC using natural language — from a phone or from the desktop itself — through an AI "brain" that understands commands, plans steps, and executes them on the OS in real time.

## How it works

```
User (Mobile / Desktop App)
        │  WebSocket
        ▼
   FastAPI Backend  ──▶  AI Brain (LLM + LangChain/CrewAI)
        │                       │
        │                Task Planner
        ▼                       ▼
  Desktop App  ──▶  Local Agent API  ──▶  Python Automation Agent  ──▶  OS
```

1. User sends a command in plain language from the mobile or desktop app.
2. Command reaches the FastAPI backend over WebSocket.
3. The AI Brain (LLM-based, LangChain/CrewAI) interprets intent and the Task Planner breaks it into executable steps.
4. Steps are dispatched to the local Python Agent running on the target machine.
5. The agent executes the steps on the OS (files, apps, browser, email, etc.) and streams status/results back up the chain in real time.

## Core capabilities

- File management (create, move, search, organize files)
- Application control (launch, close, automate desktop apps)
- Browser automation
- Email automation
- Task scheduling and workflows
- Command history and execution logs
- Persistent memory (remembers user context/preferences across sessions)
- Habit learning (adapts to recurring user patterns)
- Real-time device monitoring (CPU/memory via the local agent)

## Project structure

| Directory | Purpose |
|---|---|
| `neurodesk-backend/` | FastAPI backend — API, auth, AI orchestration, database |
| `neurodesk_agent/` | Lightweight Python agent that runs on the target PC and executes tasks |
| `neurodesk_mobile/` | Flutter mobile app (phone client) |
| `neurodesk_desktop/` | Flutter desktop app (Windows client + pairing) |
| `projectdocument.md` | Original project design/vision document |

### `neurodesk-backend/` (FastAPI)

- `app/api/` — REST/WebSocket endpoints: `auth`, `agent`, `automation`, `chat`, `commands`, `devices`, `email`, `files`, `habits`, `memory`, `notifications`, `screen`, `system`, `task_executions`, `workflows`
- `app/agents/` — `crew_agent.py` (CrewAI), `langchain_agent.py` (LangChain) — AI orchestration/planning
- `app/services/` — `ai_service.py`
- `app/database/models.py` — `User`, `Device`, `Command`, `CommandHistory`, `ExecutionLogs`, `UserMemory`, `AutomationTask`, `TaskExecution`, `Habit`, `Workflow`, `WorkflowStep`, `AIMemory`, `Notification`, `DeviceLog`
- `app/core/config.py` — settings loaded from `.env`: `DATABASE_URL`, `SECRET_KEY`, `ALGORITHM`, plus optional `CLAUDE_API_KEY`, `OPENAI_API_KEY`, `REPLICATE_API_TOKEN`, `GROQ_API_KEY`

**Stack:** FastAPI, Uvicorn, SQLAlchemy + psycopg2 (PostgreSQL), python-jose / passlib / bcrypt (auth), WebSockets, LangChain, CrewAI, Anthropic/OpenAI/Replicate SDKs, pydantic, psutil, tiktoken.

### `neurodesk_agent/` (Python, runs on the target PC)

Local FastAPI server (port `8002`) that receives task requests from the desktop app/backend and executes them on Windows.

- `agent/main.py` — exposes `/`, `/status` (CPU/mem via psutil), and execution endpoints
- `agent/tools/` — `application_tool.py`, `browser_tool.py`, `email_tool.py`, `file_tool.py`, `system_tool.py`
- `agent/services/` — `execution_service.py`, `memory_service.py`

**Stack:** FastAPI, Uvicorn, psutil, requests — no LLM dependencies; pure execution layer.

### `neurodesk_mobile/` (Flutter)

Features: auth, chat, dashboard, history, profile.

**Stack:** Flutter, Riverpod, Hive/hive_flutter (local storage), web_socket_channel, dio, google_fonts, shared_preferences, mobile_scanner (QR pairing), intl, path_provider.

### `neurodesk_desktop/` (Flutter)

Features: about, agent, apps, auth, chat, connection, dashboard, history, memory, schedules, settings, splash.

**Stack:** Flutter, Riverpod, go_router, qr_flutter (pairing), network_info_plus, encrypt, shared_preferences, http, device_info_plus, web_socket_channel, flutter_svg, google_fonts.

## Getting started

### Backend

```bash
cd neurodesk-backend
python -m venv venv
venv\Scripts\activate        # Windows
pip install -r requirements.txt
```

Create `neurodesk-backend/.env`:

```
DATABASE_URL=postgresql://<user>:<password>@localhost:5432/NeuroDeskAI
SECRET_KEY=<your-secret-key>
ALGORITHM=HS256
CLAUDE_API_KEY=<optional>
OPENAI_API_KEY=<optional>
REPLICATE_API_TOKEN=<optional>
GROQ_API_KEY=<optional>
```

Run:

```bash
python run.py
# or
uvicorn app.main:app --host 0.0.0.0 --port 8001
```

- Swagger UI: `http://127.0.0.1:8001/docs`
- ReDoc: `http://127.0.0.1:8001/redoc`

### Local agent (on the target Windows PC)

```bash
cd neurodesk_agent
pip install -r requirements.txt
python run_agent.py
```

Runs on port `8002`.

### Mobile / Desktop apps

```bash
cd neurodesk_mobile   # or neurodesk_desktop
flutter pub get
flutter run
```

## Security notes

- `.env` files, virtual environments, build artifacts, and databases are gitignored — never commit real secrets.
- Auth uses JWT (python-jose) with bcrypt-hashed passwords.
