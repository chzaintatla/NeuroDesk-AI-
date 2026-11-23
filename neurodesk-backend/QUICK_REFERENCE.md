# NeuroDesk Ai - Quick Reference Cheat Sheet

## 📦 All Installed Libraries (60 packages)

### Essential Web Framework
```python
from fastapi import FastAPI, Depends, HTTPException
from uvicorn import run
from pydantic import BaseModel, Field
from starlette.responses import JSONResponse
```

### Database & ORM
```python
from sqlalchemy import Column, String, Integer, ForeignKey, create_engine
from sqlalchemy.orm import Session, sessionmaker, relationship
```

### Authentication
```python
from passlib.context import CryptContext
from jose import jwt, JWTError
from fastapi.security import OAuth2PasswordBearer, OAuth2PasswordRequestForm
```

### Configuration
```python
from pydantic_settings import BaseSettings
from dotenv import load_dotenv
import os
```

### AI/ML
```python
from anthropic import Anthropic
from langchain.llms import Anthropic as LangChainAnthropic
import replicate
```

### Real-time & HTTP
```python
from fastapi import WebSocket, WebSocketDisconnect
import httpx
import requests
```

### Utilities
```python
from typing import Optional, List, Dict
from datetime import datetime, timedelta
import json
from uuid import uuid4
```

---

## 🔧 Common Code Patterns

### 1. Create SQLAlchemy Model
```python
from sqlalchemy import Column, Integer, String, DateTime, ForeignKey
from app.database.db import Base
from datetime import datetime

class User(Base):
    __tablename__ = "users"
    id = Column(Integer, primary_key=True)
    name = Column(String)
    email = Column(String, unique=True)
    password = Column(String)
    created_at = Column(DateTime, default=datetime.utcnow)
```

### 2. Create Pydantic Schema
```python
from pydantic import BaseModel, Field
from typing import Optional
from datetime import datetime

class UserCreate(BaseModel):
    name: str = Field(..., min_length=1)
    email: str = Field(..., regex=r"^[\w\.-]+@[\w\.-]")
    password: str = Field(..., min_length=8)

class UserOut(BaseModel):
    id: int
    name: str
    email: str
    created_at: datetime
    
    class Config:
        from_attributes = True  # For ORM
```

### 3. Create Dependency (get_db)
```python
from sqlalchemy.orm import Session
from app.database.db import SessionLocal

def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
```

### 4. Hash & Verify Passwords
```python
from passlib.context import CryptContext

pwd_context = CryptContext(schemes=["bcrypt"])

def hash_password(password: str) -> str:
    return pwd_context.hash(password)

def verify_password(plain: str, hashed: str) -> bool:
    return pwd_context.verify(plain, hashed)
```

### 5. Create JWT Token
```python
from jose import jwt
from datetime import datetime, timedelta

SECRET_KEY = "your-secret-key"
ALGORITHM = "HS256"

def create_token(data: dict, expires_delta: timedelta = None):
    to_encode = data.copy()
    if expires_delta:
        expire = datetime.utcnow() + expires_delta
    else:
        expire = datetime.utcnow() + timedelta(hours=1)
    
    to_encode.update({"exp": expire})
    encoded = jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)
    return encoded

def verify_token(token: str):
    payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    return payload.get("sub")
```

### 6. Protected Endpoint
```python
from fastapi.security import OAuth2PasswordBearer

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="login")

async def get_current_user(token: str = Depends(oauth2_scheme)):
    email = verify_token(token)
    return email

@app.get("/me")
def get_me(current_user: str = Depends(get_current_user)):
    return {"email": current_user}
```

### 7. Database Query
```python
@app.get("/users/{user_id}")
def get_user(user_id: int, db: Session = Depends(get_db)):
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404)
    return user
```

### 8. Create Record
```python
@app.post("/users/")
def create_user(user: UserCreate, db: Session = Depends(get_db)):
    new_user = User(
        name=user.name,
        email=user.email,
        password=hash_password(user.password)
    )
    db.add(new_user)
    db.commit()
    db.refresh(new_user)
    return new_user
```

### 9. Update Record
```python
@app.put("/users/{user_id}")
def update_user(user_id: int, user: UserCreate, db: Session = Depends(get_db)):
    db_user = db.query(User).filter(User.id == user_id).first()
    if not db_user:
        raise HTTPException(status_code=404)
    
    db_user.name = user.name
    db_user.email = user.email
    db.commit()
    db.refresh(db_user)
    return db_user
```

### 10. Delete Record
```python
@app.delete("/users/{user_id}")
def delete_user(user_id: int, db: Session = Depends(get_db)):
    db_user = db.query(User).filter(User.id == user_id).first()
    if not db_user:
        raise HTTPException(status_code=404)
    
    db.delete(db_user)
    db.commit()
    return {"message": "Deleted"}
```

### 11. Use Anthropic Claude
```python
from anthropic import Anthropic
from app.core.config import settings

client = Anthropic(api_key=settings.CLAUDE_API_KEY)

message = client.messages.create(
    model="claude-3-5-sonnet-20241022",
    max_tokens=1024,
    messages=[
        {"role": "user", "content": "Your prompt here"}
    ]
)

response = message.content[0].text
```

### 12. WebSocket Connection
```python
@app.websocket("/ws/{device_id}")
async def websocket_endpoint(websocket: WebSocket, device_id: int):
    await websocket.accept()
    try:
        while True:
            data = await websocket.receive_text()
            await websocket.send_text(f"Echo: {data}")
    except WebSocketDisconnect:
        print(f"Device {device_id} disconnected")
```

### 13. Make HTTP Request (Async)
```python
import httpx

async def fetch_data():
    async with httpx.AsyncClient() as client:
        response = await client.get("https://api.example.com/data")
        return response.json()
```

### 14. Retry Logic
```python
from tenacity import retry, stop_after_attempt, wait_exponential

@retry(stop=stop_after_attempt(3), wait=wait_exponential())
def flaky_operation():
    # Code that might fail
    return data
```

### 15. Form Data
```python
@app.post("/upload/")
async def upload(file: UploadFile = File(...)):
    contents = await file.read()
    return {"filename": file.filename}
```

---

## 📊 HTTP Methods Quick Reference

```python
# GET - Retrieve data
@app.get("/items/{item_id}")
def get_item(item_id: int):
    return {"item_id": item_id}

# POST - Create data
@app.post("/items/")
def create_item(item: ItemSchema):
    return item

# PUT - Update entire resource
@app.put("/items/{item_id}")
def update_item(item_id: int, item: ItemSchema):
    return {"item_id": item_id, **item.dict()}

# PATCH - Update partial resource
@app.patch("/items/{item_id}")
def partial_update(item_id: int, item: dict):
    return {"item_id": item_id, "updates": item}

# DELETE - Remove resource
@app.delete("/items/{item_id}")
def delete_item(item_id: int):
    return {"deleted": item_id}
```

---

## 🔒 Status Codes Reference

```python
from fastapi import status

# Success Codes
status.HTTP_200_OK              # 200 - Request successful
status.HTTP_201_CREATED         # 201 - Resource created
status.HTTP_204_NO_CONTENT      # 204 - No content to return

# Client Error Codes
status.HTTP_400_BAD_REQUEST     # 400 - Invalid request
status.HTTP_401_UNAUTHORIZED    # 401 - Authentication required
status.HTTP_403_FORBIDDEN       # 403 - Access denied
status.HTTP_404_NOT_FOUND       # 404 - Resource not found
status.HTTP_409_CONFLICT        # 409 - Conflict (e.g., duplicate)

# Server Error Codes
status.HTTP_500_INTERNAL_SERVER_ERROR  # 500 - Server error
status.HTTP_503_SERVICE_UNAVAILABLE    # 503 - Service unavailable
```

---

## 🧪 Testing Commands

```bash
# Start backend
python run.py

# Run specific endpoint test
curl -X GET "http://localhost:8001/api/endpoint"

# POST with JSON
curl -X POST "http://localhost:8001/api/endpoint" \
  -H "Content-Type: application/json" \
  -d '{"key":"value"}'

# With authentication
curl -X GET "http://localhost:8001/api/protected" \
  -H "Authorization: Bearer YOUR_TOKEN"
```

---

## 🐍 Python Virtual Environment Commands

```bash
# Activate venv
./venv/Scripts/activate  # Windows
source venv/bin/activate  # Linux/Mac

# Install packages
pip install package-name

# Install from requirements
pip install -r requirements.txt

# Freeze requirements
pip freeze > requirements.txt

# Deactivate venv
deactivate
```

---

## 📝 .env File Example

```
# Database
DATABASE_URL=sqlite:///./neurodesk.db

# Security
SECRET_KEY=your-super-secret-key-here
ALGORITHM=HS256

# APIs
CLAUDE_API_KEY=sk-ant-xxxxx
REPLICATE_API_TOKEN=xxxxx

# Server
HOST=0.0.0.0
PORT=8001
DEBUG=False
```

---

## 🚀 API Documentation

- **Swagger UI**: http://localhost:8001/docs
- **ReDoc**: http://localhost:8001/redoc
- **OpenAPI JSON**: http://localhost:8001/openapi.json

---

## 📚 File Structure

```
neurodesk-backend/
├── app/
│   ├── __init__.py
│   ├── main.py              # FastAPI app & routes
│   ├── api/                 # Route handlers
│   │   ├── auth.py
│   │   ├── devices.py
│   │   ├── commands.py
│   │   └── deps.py          # Dependencies
│   ├── database/
│   │   ├── db.py            # Database config
│   │   └── models.py        # SQLAlchemy models
│   ├── schemas/             # Pydantic schemas
│   ├── services/            # Business logic
│   ├── core/
│   │   ├── config.py        # Settings
│   │   └── security.py      # Auth functions
│   └── websocket/
│       └── manager.py       # WebSocket handler
├── run.py                   # Entry point
├── requirements.txt         # Dependencies
└── .env                     # Environment variables
```

---

## ✨ Tips & Best Practices

1. **Always use dependencies** for database sessions
2. **Hash passwords** - never store plain text
3. **Use environment variables** for secrets
4. **Validate input** with Pydantic
5. **Handle errors** gracefully with HTTPException
6. **Use type hints** for better code quality
7. **Keep database sessions** in try/finally blocks
8. **Test your API** with FastAPI's automatic docs
9. **Use descriptive names** for routes and functions
10. **Document your endpoints** with docstrings

---

## 🆘 Common Issues & Solutions

**Issue**: Database connection refused
**Solution**: Check DATABASE_URL in .env, ensure SQLite file path is correct

**Issue**: JWT token expired
**Solution**: Create new token, increase ACCESS_TOKEN_EXPIRE_MINUTES in .env

**Issue**: CORS errors
**Solution**: Add CORSMiddleware to FastAPI app

**Issue**: WebSocket connection refused
**Solution**: Ensure WebSocket path is correct, client is using ws:// protocol

**Issue**: Module not found
**Solution**: Check virtual environment is activated, run `pip install -r requirements.txt`

---

## 📞 Getting Help

1. Check FastAPI docs: https://fastapi.tiangolo.com/
2. SQLAlchemy docs: https://docs.sqlalchemy.org/
3. Check your API docs at: http://localhost:8001/docs
4. Look at LIBRARY_USAGE_GUIDE.md for detailed examples
5. Check PRACTICAL_EXAMPLES.md for real code samples

---

**Your Backend is Ready to Use!** 🎉
