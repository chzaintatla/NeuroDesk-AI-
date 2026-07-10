# NeuroDesk AI Backend - Setup & Run Instructions

Follow these steps to set up the environment and run the backend server.

## 1. Create Virtual Environment
Run this in the root `neurodesk-backend` directory:
```powershell
python -m venv venv
```

## 2. Activate Virtual Environment
**Windows:**
```powershell
.\venv\Scripts\activate
```

**Mac/Linux:**
```bash
source venv/bin/activate
```

## 3. Install All Dependencies
```powershell
pip install -r requirements.txt
```

*Note: If you have issues with CrewAI/LangChain resolution, you can install the core API requirements first:*
```powershell
pip install fastapi uvicorn sqlalchemy psycopg2-binary python-jose passlib[bcrypt] python-dotenv pydantic pydantic-settings
```

## 4. Run the Backend Server
```powershell
python run.py
```

## 5. Access API Documentation
Once the server is running, open your browser to:
**http://127.0.0.1:8000/docs**

---
### Environment Configuration
Ensure your `.env` file is configured with your database and API keys:
- `DATABASE_URL` (PostgreSQL)
- `SECRET_KEY` (For JWT)
- `CLAUDE_API_KEY` (Replicate/Anthropic)
