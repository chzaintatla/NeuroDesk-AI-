# NeuroDesk AI — Project Document

> **NeuroDesk AI** is a production-ready, AI-powered desktop automation platform that lets users control their Windows computer using natural language commands from both a **Flutter Mobile App** and a **Flutter Desktop App**. An LLM-based **AI Brain** interprets instructions, a **Task Planner** breaks them into structured steps, and a **Python Automation Agent** executes them on the operating system — with real-time status streamed back over WebSocket.

---

## Table of Contents

1. [Project Overview](#1-project-overview)
2. [System Architecture](#2-system-architecture)
3. [Mobile Application](#3-mobile-application)
4. [Backend](#4-backend)
5. [AI Brain](#5-ai-brain)
6. [Flutter Desktop Application](#6-flutter-desktop-application)
7. [Python Automation Agent](#7-python-automation-agent)
8. [Memory System](#8-memory-system)
9. [Real-Time Communication](#9-real-time-communication)
10. [Security](#10-security)
11. [Deployment](#11-deployment)
12. [Development Roadmap](#12-development-roadmap)

---

## 1. Project Overview

NeuroDesk AI combines mobile control, desktop automation, AI planning, persistent memory, and real-time execution into a single intelligent assistant.

### Platform Components

| # | Component | Role |
|---|-----------|------|
| 1 | Flutter Mobile App | Remote natural-language control of the desktop |
| 2 | Flutter Desktop Application | Local control surface + bridge to the agent |
| 3 | FastAPI Backend | Auth, orchestration, WebSocket hub, persistence |
| 4 | PostgreSQL Database | Durable storage for users, commands, memory, schedules |
| 5 | AI Brain (OpenAI + LangChain) | Understands commands, plans tasks, selects tools |
| 6 | Python Automation Agent | Executes tasks on the Windows OS |
| 7 | WebSocket Real-Time Communication | Live, bidirectional task & status streaming |

### Supported Capabilities

- File Management
- Application Control
- Browser Automation
- Email Automation
- Task Scheduling
- Command History
- Persistent Memory
- User Habit Learning
- Real-Time Task Monitoring

---

## 2. System Architecture

End-to-end command flow, from user intent to OS execution and back:

```
User
  ↓
Flutter Mobile App
  ↓
WebSocket
  ↓
FastAPI Backend
  ↓
AI Brain (LLM + LangChain)
  ↓
Task Planner
  ↓
Flutter Desktop Application
  ↓
Local Agent API
  ↓
Python Automation Agent
  ↓
Operating System
```

```mermaid
flowchart TD
    U[User] --> M[Flutter Mobile App]
    U --> D[Flutter Desktop App]
    M -->|WebSocket| B[FastAPI Backend]
    B --> AI[AI Brain — LLM + LangChain]
    AI --> P[Task Planner]
    P --> B
    B -->|WebSocket| D
    D -->|Local Agent API| AG[Python Automation Agent]
    AG --> OS[Operating System]
    OS -->|Status| AG
    AG -->|Status| D
    D -->|WebSocket| B
    B -->|WebSocket| M
```

---

## 3. Mobile Application

| Aspect | Choice |
|--------|--------|
| Framework | Flutter |
| Architecture | MVVM |
| State Management | Riverpod |
| Target | Android, iOS |

### Libraries

| Category | Packages |
|----------|----------|
| Core | `flutter_riverpod`, `go_router`, `dio`, `flutter_secure_storage`, `shared_preferences` |
| Communication | `web_socket_channel` |
| UI | `flutter_screenutil`, `google_fonts`, `lottie`, `flutter_svg` |
| Voice Commands | `speech_to_text` |
| Notifications | `flutter_local_notifications` |
| Authentication | `jwt_decoder` |

### Screens

| Screen | Contents |
|--------|----------|
| Splash | Logo animation, app initialization |
| Onboarding | Welcome, AI features, automation features, memory features |
| Authentication | Login, Register, Forgot Password |
| Dashboard | Device status, recent commands, AI suggestions |
| Chat | Text commands, voice commands, real-time responses |
| History | Command history, search history |
| Memory | Habits, preferences |
| Notifications | Task updates |
| Profile | User settings |

### MVVM Folder Structure

```
lib/
  core/
    services/
    constants/
    theme/
  models/
  features/
    auth/
    chat/
    home/
    history/
    memory/
    profile/
    settings/
  viewmodels/
  repositories/
  widgets/
```

---

## 4. Backend

| Aspect | Choice |
|--------|--------|
| Framework | FastAPI |
| Architecture | Clean Architecture |

### Libraries

`fastapi`, `uvicorn`, `sqlalchemy`, `alembic`, `pydantic`, `python-jose`, `passlib`, `websockets`, `redis`, `asyncpg`, `langchain`, `openai`

### Folder Structure

```
app/
  api/
  auth/
  websocket/
  agent/
  services/
  repositories/
  database/
  models/
  schemas/
  memory/
  scheduler/
```

### Authentication APIs

| Method | Endpoint | Purpose |
|--------|----------|---------|
| POST | `/auth/register` | Create a new account |
| POST | `/auth/login` | Authenticate, issue tokens |
| POST | `/auth/refresh` | Refresh access token |
| GET | `/auth/profile` | Current user profile |

### Device APIs

| Method | Endpoint | Purpose |
|--------|----------|---------|
| POST | `/desktop/connect` | Register/connect a desktop |
| GET | `/desktop/status` | Desktop connection status |

### WebSocket

A single endpoint handles all real-time traffic:

```
/ws/agent
```

Used for four message directions:

- Mobile → Backend
- Backend → Desktop
- Desktop → Backend
- Backend → Mobile

### PostgreSQL Tables

`users`, `desktop_connections`, `commands`, `executions`, `memory`, `habits`, `notifications`, `schedules`

### Redis Usage

- Online status
- Active tasks
- Active sessions
- Temporary memory

---

## 5. AI Brain

| Aspect | Choice |
|--------|--------|
| AI Provider | OpenAI API |
| Framework | LangChain |

### Responsibilities

- Understand commands
- Generate plans
- Select tools
- Create structured tasks
- Learn user preferences

### Example — Command to Structured Task

User:

```
Install VS Code
```

AI output:

```json
{
  "tool": "application",
  "action": "install",
  "target": "VS Code"
}
```

### Example — Multi-Step Planner

User:

```
Find report.pdf and email it
```

Planner:

```
Step 1  Search file
Step 2  Get file path
Step 3  Create email
Step 4  Attach file
Step 5  Send email
```

---

## 6. Flutter Desktop Application

| Aspect | Choice |
|--------|--------|
| Framework | Flutter Desktop |
| Target | Windows |
| Architecture | MVVM |
| State Management | Riverpod |

### Libraries

`flutter_riverpod`, `go_router`, `dio`, `web_socket_channel`, `window_manager`, `system_tray`, `flutter_svg`, `lottie`

### Screens

Splash · Onboarding · Login · Desktop Connection · Dashboard · Chat Assistant · Task History · Schedules · Memory · Notifications · Settings · About

### Dashboard Widgets

- Agent Status
- System Status
- CPU Usage
- RAM Usage
- Running Tasks
- Recent Commands
- AI Suggestions

### Folder Structure

```
lib/
  features/
    dashboard/
    chat/
    history/
    memory/
    settings/
    notifications/
  viewmodels/
  repositories/
  widgets/
```

---

## 7. Python Automation Agent

| Aspect | Choice |
|--------|--------|
| Language | Python |

### Libraries

`playwright`, `psutil`, `watchdog`, `pyautogui`, `subprocess`, `os`, `pathlib`, `schedule`, `pywin32`, `requests`, `fastapi`, `uvicorn`

### Architecture

```
agent/
  main.py
  tools/
    file_tool.py
    browser_tool.py
    email_tool.py
    application_tool.py
    system_tool.py
  services/
    execution_service.py
    memory_service.py
  models/
    task.py
    command.py
```

### Tool Responsibilities

| Tool | Functions |
|------|-----------|
| File Tool | `search_file()`, `create_file()`, `delete_file()`, `move_file()`, `rename_file()` |
| Application Tool | `open_app()`, `close_app()`, `install_app()`, `uninstall_app()` |
| Browser Tool | `open_website()`, `google_search()`, `fill_form()`, `login()`, `download_file()` |
| Email Tool | `send_email()`, `read_email()`, `summarize_email()` |
| System Tool | `shutdown()`, `restart()`, `execute_command()`, `get_system_info()` |

### Local Agent Communication

The Python agent runs a local HTTP server:

```
http://localhost:8001
```

The Flutter Desktop app communicates with it via the Dio HTTP client:

| Method | Endpoint | Purpose |
|--------|----------|---------|
| POST | `/execute` | Run a task |
| GET | `/status` | Agent / task status |
| POST | `/schedule` | Schedule a task |

---

## 8. Memory System

### Stored Data

- Commands
- Execution results
- Habits
- Preferences
- Schedules

### Example Habits

- Open VS Code daily
- Read emails at 8 AM
- Shutdown PC at 11 PM

### Memory Tables

`memory`, `habits`, `preferences`

---

## 9. Real-Time Communication

### Communication Flow

```
Mobile App
  ↓
WebSocket
  ↓
Backend
  ↓
Desktop App
  ↓
Python Agent
  ↓
Execution
  ↓
Status
  ↓
Mobile App
```

### Status Types

`Running` · `Completed` · `Failed` · `Cancelled`

---

## 10. Security

- JWT authentication
- Password hashing
- HTTPS
- Device validation
- Input validation
- Command sanitization
- Role-based access control (RBAC)
- Rate limiting

---

## 11. Deployment

### Backend

Docker · AWS EC2 · Railway · Render · Nginx

### Database

PostgreSQL

### Mobile

Android · iOS

### Desktop

- Flutter Windows app
- Python agent packaged with PyInstaller

---

## 12. Development Roadmap

### Phase 1 — Backend Foundation
- [ ] Authentication
- [ ] PostgreSQL
- [ ] WebSocket
- [ ] Redis

### Phase 2 — AI Brain
- [ ] OpenAI integration
- [ ] LangChain
- [ ] Planner

### Phase 3 — Python Agent
- [ ] File Tool
- [ ] Browser Tool
- [ ] Email Tool
- [ ] System Tool

### Phase 4 — Flutter Desktop
- [ ] Dashboard
- [ ] Chat
- [ ] History
- [ ] Memory

### Phase 5 — Flutter Mobile
- [ ] Authentication
- [ ] Dashboard
- [ ] Chat
- [ ] Notifications

### Phase 6 — Integration
- [ ] End-to-end testing
- [ ] Real-time communication
- [ ] Deployment

---

**Goal:** Build NeuroDesk AI as a modern AI-powered desktop automation platform that combines mobile control, desktop automation, AI planning, persistent memory, and real-time execution into a single intelligent assistant.
