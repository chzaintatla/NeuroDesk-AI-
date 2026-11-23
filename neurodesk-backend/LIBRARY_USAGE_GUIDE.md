# Complete Library Usage Guide for NeuroDesk Ai Backend

## 📦 Installed Libraries Overview

### Core Web Framework
- **FastAPI** - Modern API framework
- **Uvicorn** - ASGI server
- **Starlette** - Web toolkit (included with FastAPI)
- **Pydantic** - Data validation
- **Python-multipart** - Form data handling

### Database & ORM
- **SQLAlchemy** - ORM and database toolkit
- **Psycopg2-binary** - PostgreSQL adapter (optional, using SQLite now)

### Authentication & Security
- **Python-jose** - JWT tokens
- **Passlib[bcrypt]** - Password hashing
- **Bcrypt** - Password encryption

### Configuration
- **Python-dotenv** - Load environment variables
- **Pydantic-settings** - Settings management

### AI/ML Libraries
- **LangChain** - LLM framework
- **Anthropic** - Claude AI API
- **Replicate** - Replicate API for ML models
- **CrewAI** - Multi-agent AI framework

### WebSocket & Real-time
- **Websockets** - WebSocket support
- **Starlette** (for WebSocket manager)

### HTTP Client
- **Httpx** - Async HTTP client
- **Requests** - HTTP library

### Utilities
- **Python-dotenv** - Environment variables
- **UUID-utils** - UUID generation
- **PyYAML** - YAML parsing
- **Tenacity** - Retry logic

---

## 🚀 How to Use Each Library

### 1. **FastAPI - Web Framework**

```python
from fastapi import FastAPI, Depends, HTTPException, status
from pydantic import BaseModel

app = FastAPI(title="NeuroDesk Ai", version="1.0.0")

# Define data model
class Item(BaseModel):
    name: str
    description: str = None

# Create endpoint
@app.get("/")
async def root():
    return {"message": "Welcome to NeuroDesk Ai"}

# POST endpoint with data validation
@app.post("/items/")
async def create_item(item: Item):
    return item

# GET with path parameter
@app.get("/items/{item_id}")
async def get_item(item_id: int):
    return {"item_id": item_id}

# Endpoint with query parameters
@app.get("/search/")
async def search(q: str, skip: int = 0, limit: int = 10):
    return {"query": q, "skip": skip, "limit": limit}
```

### 2. **SQLAlchemy - Database ORM**

```python
from sqlalchemy import create_engine, Column, Integer, String, ForeignKey
from sqlalchemy.orm import sessionmaker, relationship, Session
from sqlalchemy.ext.declarative import declarative_base

# Create database models
Base = declarative_base()

class User(Base):
    __tablename__ = "users"
    id = Column(Integer, primary_key=True)
    name = Column(String)
    email = Column(String, unique=True)
    devices = relationship("Device", back_populates="owner")

class Device(Base):
    __tablename__ = "devices"
    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    device_name = Column(String)
    owner = relationship("User", back_populates="devices")

# Database operations
from app.database.db import SessionLocal

# Get a database session
def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()

# Create user
@app.post("/users/")
def create_user(user_data: dict, db: Session = Depends(get_db)):
    new_user = User(name=user_data["name"], email=user_data["email"])
    db.add(new_user)
    db.commit()
    db.refresh(new_user)
    return new_user

# Query user
def get_user_by_email(email: str, db: Session):
    return db.query(User).filter(User.email == email).first()

# Update user
def update_user(user_id: int, data: dict, db: Session):
    user = db.query(User).filter(User.id == user_id).first()
    for key, value in data.items():
        setattr(user, key, value)
    db.commit()
    return user

# Delete user
def delete_user(user_id: int, db: Session):
    user = db.query(User).filter(User.id == user_id).first()
    if user:
        db.delete(user)
        db.commit()
    return user
```

### 3. **Pydantic - Data Validation**

```python
from pydantic import BaseModel, Field, validator
from typing import Optional, List
from datetime import datetime

class UserSchema(BaseModel):
    name: str = Field(..., min_length=1, max_length=100)
    email: str = Field(..., regex=r"^[\w\.-]+@[\w\.-]+\.\w+$")
    age: Optional[int] = Field(None, ge=0, le=150)
    
    @validator('name')
    def name_must_be_alpha(cls, v):
        if not v.isalpha():
            raise ValueError('Name must contain only letters')
        return v
    
    class Config:
        from_attributes = True  # For ORM mode (Pydantic v2)

class DeviceSchema(BaseModel):
    device_name: str
    os: str
    status: str = "active"
    last_seen: datetime
```

### 4. **Authentication with Python-jose & Passlib**

```python
from datetime import datetime, timedelta
from passlib.context import CryptContext
from jose import JWTError, jwt
from fastapi.security import OAuth2PasswordBearer

SECRET_KEY = "your-secret-key-here"
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 60

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="token")

# Hash password
def hash_password(password: str) -> str:
    return pwd_context.hash(password)

# Verify password
def verify_password(plain_password: str, hashed_password: str) -> bool:
    return pwd_context.verify(plain_password, hashed_password)

# Create access token
def create_access_token(data: dict, expires_delta: Optional[timedelta] = None):
    to_encode = data.copy()
    if expires_delta:
        expire = datetime.utcnow() + expires_delta
    else:
        expire = datetime.utcnow() + timedelta(minutes=15)
    
    to_encode.update({"exp": expire})
    encoded_jwt = jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)
    return encoded_jwt

# Verify token and get current user
def verify_token(token: str):
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        email: str = payload.get("sub")
        if email is None:
            raise HTTPException(status_code=401, detail="Invalid token")
        return email
    except JWTError:
        raise HTTPException(status_code=401, detail="Invalid token")

@app.post("/login")
def login(email: str, password: str, db: Session = Depends(get_db)):
    user = get_user_by_email(email, db)
    if not user or not verify_password(password, user.password):
        raise HTTPException(status_code=401, detail="Invalid credentials")
    
    access_token_expires = timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    access_token = create_access_token(
        data={"sub": user.email}, expires_delta=access_token_expires
    )
    return {"access_token": access_token, "token_type": "bearer"}

# Protected endpoint
@app.get("/me")
def get_current_user(token: str = Depends(oauth2_scheme), db: Session = Depends(get_db)):
    email = verify_token(token)
    user = get_user_by_email(email, db)
    if user is None:
        raise HTTPException(status_code=401, detail="User not found")
    return user
```

### 5. **Environment Variables with Python-dotenv**

```python
from pydantic_settings import BaseSettings
from dotenv import load_dotenv
import os

load_dotenv()  # Load from .env file

class Settings(BaseSettings):
    DATABASE_URL: str
    SECRET_KEY: str
    ALGORITHM: str
    CLAUDE_API_KEY: str
    REPLICATE_API_TOKEN: str
    
    class Config:
        env_file = ".env"

settings = Settings()

# Usage in your code
@app.get("/config")
def get_config():
    return {
        "database": settings.DATABASE_URL,
        "algorithm": settings.ALGORITHM
    }
```

### 6. **LangChain - LLM Integration**

```python
from langchain.llms import Anthropic
from langchain.prompts import PromptTemplate
from langchain.chains import LLMChain

# Initialize Claude API
from anthropic import Anthropic as AnthropicClient

client = AnthropicClient(api_key=settings.CLAUDE_API_KEY)

@app.post("/ai/analyze")
def analyze_with_ai(text: str):
    message = client.messages.create(
        model="claude-3-5-sonnet-20241022",
        max_tokens=1024,
        messages=[
            {"role": "user", "content": f"Analyze this: {text}"}
        ]
    )
    return {"analysis": message.content[0].text}

# Using LangChain chains
from langchain_community.llms import Anthropic

llm = Anthropic(api_key=settings.CLAUDE_API_KEY)

template = "You are a helpful assistant. Answer this question: {question}"
prompt = PromptTemplate(input_variables=["question"], template=template)
chain = LLMChain(llm=llm, prompt=prompt)

@app.post("/ai/chat")
def chat_with_ai(question: str):
    response = chain.run(question=question)
    return {"response": response}
```

### 7. **WebSocket - Real-time Communication**

```python
from fastapi import WebSocket, WebSocketDisconnect
from typing import List

class ConnectionManager:
    def __init__(self):
        self.active_connections: List[WebSocket] = []
    
    async def connect(self, websocket: WebSocket):
        await websocket.accept()
        self.active_connections.append(websocket)
    
    def disconnect(self, websocket: WebSocket):
        self.active_connections.remove(websocket)
    
    async def broadcast(self, message: str):
        for connection in self.active_connections:
            await connection.send_text(message)

manager = ConnectionManager()

@app.websocket("/ws/{device_id}")
async def websocket_endpoint(websocket: WebSocket, device_id: int):
    await manager.connect(websocket)
    try:
        while True:
            data = await websocket.receive_text()
            await manager.broadcast(f"Device {device_id}: {data}")
    except WebSocketDisconnect:
        manager.disconnect(websocket)
        await manager.broadcast(f"Device {device_id} disconnected")
```

### 8. **Replicate - ML Model API**

```python
import replicate

@app.post("/ml/generate")
def generate_with_ml(prompt: str):
    output = replicate.run(
        "stability-ai/stable-diffusion:db21e45d3f7023abc2a46cdf72d51735649a3129ed80dc5ae851f8658ae4a518",
        input={"prompt": prompt}
    )
    return {"output": output}
```

### 9. **Httpx - Async HTTP Requests**

```python
import httpx

@app.get("/external-api")
async def call_external_api():
    async with httpx.AsyncClient() as client:
        response = await client.get("https://api.example.com/data")
        return response.json()
```

### 10. **Tenacity - Retry Logic**

```python
from tenacity import retry, stop_after_attempt, wait_exponential

@retry(stop=stop_after_attempt(3), wait=wait_exponential(multiplier=1, min=2, max=10))
def flaky_function():
    # This will retry up to 3 times with exponential backoff
    return get_data_from_api()

@app.post("/retry-example")
def retry_example():
    return flaky_function()
```

### 11. **Requests - HTTP Library**

```python
import requests

@app.get("/fetch-data")
def fetch_external_data():
    response = requests.get("https://api.example.com/data")
    return response.json()

@app.post("/send-data")
def send_data(data: dict):
    response = requests.post(
        "https://api.example.com/endpoint",
        json=data,
        headers={"Authorization": "Bearer token"}
    )
    return response.json()
```

---

## 📋 Common Patterns in Your Code

### Pattern 1: Protected Endpoint with Database
```python
@app.get("/devices/")
def get_user_devices(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    devices = db.query(Device).filter(Device.user_id == current_user.id).all()
    return devices
```

### Pattern 2: Create Resource with Validation
```python
@app.post("/devices/")
def create_device(
    device: DeviceCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    new_device = Device(
        user_id=current_user.id,
        device_name=device.device_name,
        os=device.os
    )
    db.add(new_device)
    db.commit()
    db.refresh(new_device)
    return new_device
```

### Pattern 3: Execute Command with AI Analysis
```python
@app.post("/execute-command/")
async def execute_command(
    command_data: CommandCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Save command to database
    new_command = Command(
        user_id=current_user.id,
        device_id=command_data.device_id,
        command=command_data.command,
        status="pending"
    )
    db.add(new_command)
    db.commit()
    
    # Use AI to analyze
    analysis = client.messages.create(
        model="claude-3-5-sonnet-20241022",
        max_tokens=1024,
        messages=[{"role": "user", "content": f"Execute: {command_data.command}"}]
    )
    
    new_command.execution_plan = analysis.content[0].text
    db.commit()
    
    return new_command
```

---

## 🔧 Quick Setup Checklist

✅ All libraries are installed  
✅ Database configured (SQLite)  
✅ Environment variables loaded from .env  
✅ FastAPI server running on http://localhost:8001  
✅ WebSocket enabled for real-time communication  
✅ Authentication configured  
✅ AI integration ready (Anthropic/Claude)  

## 📚 Documentation Links

- FastAPI: https://fastapi.tiangolo.com/
- SQLAlchemy: https://docs.sqlalchemy.org/
- Pydantic: https://docs.pydantic.dev/
- LangChain: https://python.langchain.com/
- Anthropic: https://docs.anthropic.com/
- Python-jose: https://github.com/mpdavis/python-jose
- Passlib: https://passlib.readthedocs.io/

---

## ✨ Your Backend is Ready!

The backend is currently running at **http://localhost:8001**

Test the API:
- **Docs**: http://localhost:8001/docs
- **ReDoc**: http://localhost:8001/redoc
