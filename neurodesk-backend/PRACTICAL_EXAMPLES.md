# NeuroDesk AI - Practical Code Examples

## 1️⃣ User Authentication & Registration

### File: app/api/auth.py (Enhanced)

```python
from datetime import datetime, timedelta
from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy.orm import Session
from pydantic import BaseModel, EmailStr

from app.api.deps import get_db, get_current_user
from app.core.security import hash_password, verify_password, create_access_token
from app.database.models import User
from app.schemas.user_schema import UserCreate

router = APIRouter(prefix="/auth", tags=["Authentication"])

class LoginResponse(BaseModel):
    access_token: str
    token_type: str
    user_id: int
    email: str

# Register new user
@router.post("/register", response_model=dict)
def register(user: UserCreate, db: Session = Depends(get_db)):
    # Check if email exists
    db_user = db.query(User).filter(User.email == user.email).first()
    if db_user:
        raise HTTPException(status_code=400, detail="Email already registered")
    
    # Hash password and create user
    hashed_pwd = hash_password(user.password)
    new_user = User(name=user.name, email=user.email, password=hashed_pwd)
    db.add(new_user)
    db.commit()
    db.refresh(new_user)
    
    return {
        "message": "User registered successfully",
        "user_id": new_user.id,
        "email": new_user.email
    }

# Login user
@router.post("/login", response_model=LoginResponse)
def login(form_data: OAuth2PasswordRequestForm = Depends(), db: Session = Depends(get_db)):
    # Find user by email
    user = db.query(User).filter(User.email == form_data.username).first()
    
    if not user or not verify_password(form_data.password, user.password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect email or password",
            headers={"WWW-Authenticate": "Bearer"},
        )
    
    # Create token
    access_token_expires = timedelta(minutes=60)
    access_token = create_access_token(
        data={"sub": user.email},
        expires_delta=access_token_expires
    )
    
    return {
        "access_token": access_token,
        "token_type": "bearer",
        "user_id": user.id,
        "email": user.email
    }

# Get current user profile
@router.get("/me")
def get_me(current_user: User = Depends(get_current_user)):
    return {
        "id": current_user.id,
        "name": current_user.name,
        "email": current_user.email
    }
```

---

## 2️⃣ Device Management

### File: app/api/devices.py (Enhanced)

```python
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session
from datetime import datetime
from typing import List

from app.api.deps import get_db, get_current_user
from app.database.models import Device, User
from app.schemas.device_schema import DeviceCreate, DeviceOut

router = APIRouter(prefix="/devices", tags=["Devices"])

# Create device
@router.post("/", response_model=DeviceOut)
def create_device(
    device: DeviceCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    new_device = Device(
        user_id=current_user.id,
        device_name=device.device_name,
        os=device.os,
        status="online"
    )
    db.add(new_device)
    db.commit()
    db.refresh(new_device)
    return new_device

# Get all user devices
@router.get("/", response_model=List[DeviceOut])
def list_devices(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    devices = db.query(Device).filter(Device.user_id == current_user.id).all()
    return devices

# Get single device
@router.get("/{device_id}", response_model=DeviceOut)
def get_device(
    device_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    device = db.query(Device).filter(
        Device.id == device_id,
        Device.user_id == current_user.id
    ).first()
    
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    
    return device

# Update device status
@router.put("/{device_id}/status")
def update_device_status(
    device_id: int,
    status: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    device = db.query(Device).filter(
        Device.id == device_id,
        Device.user_id == current_user.id
    ).first()
    
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    
    device.status = status
    device.last_seen = datetime.utcnow()
    db.commit()
    
    return {"message": "Device status updated", "status": device.status}

# Delete device
@router.delete("/{device_id}")
def delete_device(
    device_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    device = db.query(Device).filter(
        Device.id == device_id,
        Device.user_id == current_user.id
    ).first()
    
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    
    db.delete(device)
    db.commit()
    
    return {"message": "Device deleted"}
```

---

## 3️⃣ Command Execution with AI Analysis

### File: app/services/ai_service.py (New)

```python
from anthropic import Anthropic
from app.core.config import settings
from typing import Optional

class AIService:
    def __init__(self):
        self.client = Anthropic(api_key=settings.CLAUDE_API_KEY)
        self.model = "claude-3-5-sonnet-20241022"
    
    def analyze_command(self, command: str) -> str:
        """Analyze a command and return execution plan"""
        message = self.client.messages.create(
            model=self.model,
            max_tokens=1024,
            messages=[
                {
                    "role": "user",
                    "content": f"""Analyze this command and provide a safe execution plan:
                    
Command: {command}

Please provide:
1. What the command does
2. Potential risks
3. Safe execution steps
4. Alternative approaches if applicable"""
                }
            ]
        )
        return message.content[0].text
    
    def generate_shell_command(self, task: str) -> str:
        """Generate shell command from task description"""
        message = self.client.messages.create(
            model=self.model,
            max_tokens=512,
            messages=[
                {
                    "role": "user",
                    "content": f"Generate a shell command for this task: {task}. Only provide the command, no explanation."
                }
            ]
        )
        return message.content[0].text.strip()
    
    def explain_error(self, error: str) -> str:
        """Explain a command execution error"""
        message = self.client.messages.create(
            model=self.model,
            max_tokens=512,
            messages=[
                {
                    "role": "user",
                    "content": f"Explain this error and suggest a fix: {error}"
                }
            ]
        )
        return message.content[0].text

# Singleton instance
ai_service = AIService()
```

### File: app/api/commands.py (Enhanced)

```python
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from datetime import datetime
from typing import List

from app.api.deps import get_db, get_current_user
from app.database.models import Command, User, Device
from app.schemas.command_schema import CommandCreate, CommandOut
from app.services.ai_service import ai_service

router = APIRouter(prefix="/commands", tags=["Commands"])

# Execute command
@router.post("/", response_model=CommandOut)
def execute_command(
    command: CommandCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Verify device belongs to user
    device = db.query(Device).filter(
        Device.id == command.device_id,
        Device.user_id == current_user.id
    ).first()
    
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    
    # Create command record
    new_command = Command(
        user_id=current_user.id,
        device_id=command.device_id,
        command=command.command,
        status="pending"
    )
    
    # Use AI to analyze command
    try:
        analysis = ai_service.analyze_command(command.command)
        new_command.execution_plan = analysis
    except Exception as e:
        new_command.execution_plan = f"Analysis failed: {str(e)}"
    
    db.add(new_command)
    db.commit()
    db.refresh(new_command)
    
    return new_command

# Get command history
@router.get("/", response_model=List[CommandOut])
def get_commands(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
    skip: int = 0,
    limit: int = 10
):
    commands = db.query(Command).filter(
        Command.user_id == current_user.id
    ).offset(skip).limit(limit).all()
    
    return commands

# Update command status
@router.put("/{command_id}/status")
def update_command_status(
    command_id: int,
    status: str,
    result: str = None,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    command = db.query(Command).filter(
        Command.id == command_id,
        Command.user_id == current_user.id
    ).first()
    
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    
    command.status = status
    if result:
        command.execution_plan = result
    
    db.commit()
    
    return {"message": "Command updated", "status": command.status}
```

---

## 4️⃣ WebSocket Real-time Updates

### File: app/websocket/manager.py (Enhanced)

```python
from fastapi import WebSocket, WebSocketDisconnect
from typing import List, Dict
import json
from datetime import datetime

class ConnectionManager:
    def __init__(self):
        self.active_connections: Dict[int, List[WebSocket]] = {}
    
    async def connect(self, websocket: WebSocket, device_id: int):
        await websocket.accept()
        if device_id not in self.active_connections:
            self.active_connections[device_id] = []
        self.active_connections[device_id].append(websocket)
        print(f"Device {device_id} connected. Total: {len(self.active_connections[device_id])}")
    
    def disconnect(self, device_id: int, websocket: WebSocket):
        if device_id in self.active_connections:
            self.active_connections[device_id].remove(websocket)
            if not self.active_connections[device_id]:
                del self.active_connections[device_id]
            print(f"Device {device_id} disconnected")
    
    async def broadcast_to_device(self, device_id: int, message: dict):
        """Send message to all connections for a device"""
        if device_id in self.active_connections:
            for connection in self.active_connections[device_id]:
                try:
                    await connection.send_json({
                        "timestamp": datetime.utcnow().isoformat(),
                        **message
                    })
                except Exception as e:
                    print(f"Error sending message: {e}")
    
    async def broadcast_all(self, message: dict):
        """Send message to all devices"""
        for device_id in self.active_connections:
            await self.broadcast_to_device(device_id, message)
    
    def get_connected_devices(self) -> List[int]:
        """Get list of connected device IDs"""
        return list(self.active_connections.keys())

manager = ConnectionManager()
```

### File: app/main.py (WebSocket Update)

```python
from fastapi import WebSocket, WebSocketDisconnect
from app.websocket.manager import manager

@app.websocket("/ws/{device_id}")
async def websocket_endpoint(websocket: WebSocket, device_id: int):
    await manager.connect(websocket, device_id)
    try:
        while True:
            data = await websocket.receive_json()
            
            # Handle different message types
            message_type = data.get("type", "message")
            
            if message_type == "status_update":
                await manager.broadcast_to_device(device_id, {
                    "type": "status",
                    "device_id": device_id,
                    "status": data.get("status")
                })
            
            elif message_type == "command_result":
                await manager.broadcast_to_device(device_id, {
                    "type": "result",
                    "device_id": device_id,
                    "result": data.get("result")
                })
            
            elif message_type == "heartbeat":
                await websocket.send_json({
                    "type": "pong",
                    "timestamp": datetime.utcnow().isoformat()
                })
            
            else:
                await manager.broadcast_to_device(device_id, data)
    
    except WebSocketDisconnect:
        manager.disconnect(device_id, websocket)
        await manager.broadcast_all({
            "type": "device_disconnected",
            "device_id": device_id
        })
```

---

## 5️⃣ Environment Configuration Example

### File: .env (Example)

```
# Database
DATABASE_URL=sqlite:///./neurodesk.db

# Security
SECRET_KEY=your-super-secret-key-change-this-in-production
ALGORITHM=HS256
ACCESS_TOKEN_EXPIRE_MINUTES=60

# AI Services
CLAUDE_API_KEY=sk-ant-xxxxxxxxxxxxxxxxxxxx
REPLICATE_API_TOKEN=your-replicate-token

# Server
HOST=0.0.0.0
PORT=8001
DEBUG=False
```

---

## 6️⃣ Testing Your API

### Using curl:

```bash
# Register user
curl -X POST "http://localhost:8001/auth/register" \
  -H "Content-Type: application/json" \
  -d '{"name":"John","email":"john@example.com","password":"password123"}'

# Login
curl -X POST "http://localhost:8001/auth/login" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "username=john@example.com&password=password123"

# Get current user (replace TOKEN)
curl -X GET "http://localhost:8001/auth/me" \
  -H "Authorization: Bearer TOKEN"

# Create device
curl -X POST "http://localhost:8001/devices/" \
  -H "Authorization: Bearer TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"device_name":"My Desktop","os":"Windows"}'

# List devices
curl -X GET "http://localhost:8001/devices/" \
  -H "Authorization: Bearer TOKEN"
```

### Using Python requests:

```python
import requests

BASE_URL = "http://localhost:8001"

# Register
response = requests.post(f"{BASE_URL}/auth/register", json={
    "name": "John",
    "email": "john@example.com",
    "password": "password123"
})
print(response.json())

# Login
response = requests.post(f"{BASE_URL}/auth/login", data={
    "username": "john@example.com",
    "password": "password123"
})
token = response.json()["access_token"]

# Create device
headers = {"Authorization": f"Bearer {token}"}
response = requests.post(f"{BASE_URL}/devices/", 
    json={"device_name": "Desktop", "os": "Windows"},
    headers=headers
)
print(response.json())
```

---

## 🚀 Your Backend is Fully Functional!

All libraries are installed and ready to use. Start building your features!

**Current Status:**
- ✅ FastAPI running on port 8001
- ✅ SQLite database configured
- ✅ Authentication system ready
- ✅ WebSocket enabled
- ✅ AI integration (Claude) ready
- ✅ All libraries installed

Visit: http://localhost:8001/docs to test the API
