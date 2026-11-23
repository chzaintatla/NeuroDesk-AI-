# How to Start Server & Test All APIs

## 🚀 Starting the Server

### Method 1: Direct Python Run (Easiest)
```bash
cd e:\NeuroDeskAI\neurodesk-backend
python run.py
```

**Expected Output:**
```
INFO:     Started server process [xxxxx]
INFO:     Waiting for application startup.
INFO:     Application startup complete.
INFO:     Uvicorn running on http://0.0.0.0:8001 (Press CTRL+C to quit)
```

### Method 2: Using Virtual Environment Explicitly
```bash
cd e:\NeuroDeskAI\neurodesk-backend
./venv/Scripts/python.exe run.py
```

### Method 3: Using Uvicorn Directly
```bash
cd e:\NeuroDeskAI\neurodesk-backend
uvicorn app.main:app --host 0.0.0.0 --port 8001
```

---

## 🌐 Test APIs Without Code

### Method 1: FastAPI Interactive Docs (EASIEST!)

**Open in your browser:**
```
http://localhost:8001/docs
```

**Features:**
- ✅ Interactive API testing
- ✅ Auto-generated documentation
- ✅ Request/response examples
- ✅ Authorization testing
- ✅ Real-time API calls

**Steps to test:**
1. Open http://localhost:8001/docs
2. Click on any endpoint
3. Click "Try it out"
4. Enter parameters/data
5. Click "Execute"
6. See response

### Method 2: ReDoc (Alternative Documentation)

**Open in your browser:**
```
http://localhost:8001/redoc
```

---

## 🧪 Test APIs with cURL Commands

### 1. Health Check
```bash
curl -X GET "http://localhost:8001/" 
```

**Expected Response:**
```json
{"message": "NeuroDesk Ai Backend Running"}
```

### 2. Register New User
```bash
curl -X POST "http://localhost:8001/auth/register" ^
  -H "Content-Type: application/json" ^
  -d "{\"name\":\"John Doe\",\"email\":\"john@example.com\",\"password\":\"password123\"}"
```

**Expected Response:**
```json
{
  "message": "User registered successfully",
  "user_id": 1,
  "email": "john@example.com"
}
```

### 3. Login User
```bash
curl -X POST "http://localhost:8001/auth/login" ^
  -H "Content-Type: application/x-www-form-urlencoded" ^
  -d "username=john@example.com&password=password123"
```

**Expected Response:**
```json
{
  "access_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...",
  "token_type": "bearer",
  "user_id": 1,
  "email": "john@example.com"
}
```

**Save the token for next requests:**
```bash
set TOKEN=eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...
```

### 4. Get Current User
```bash
curl -X GET "http://localhost:8001/auth/me" ^
  -H "Authorization: Bearer %TOKEN%"
```

**Expected Response:**
```json
{
  "id": 1,
  "name": "John Doe",
  "email": "john@example.com"
}
```

### 5. Create Device
```bash
curl -X POST "http://localhost:8001/devices/" ^
  -H "Authorization: Bearer %TOKEN%" ^
  -H "Content-Type: application/json" ^
  -d "{\"device_name\":\"My Desktop\",\"os\":\"Windows\"}"
```

**Expected Response:**
```json
{
  "id": 1,
  "user_id": 1,
  "device_name": "My Desktop",
  "os": "Windows",
  "status": "online",
  "last_seen": "2026-05-12T10:30:00.000000"
}
```

### 6. List All Devices
```bash
curl -X GET "http://localhost:8001/devices/" ^
  -H "Authorization: Bearer %TOKEN%"
```

### 7. Get Specific Device
```bash
curl -X GET "http://localhost:8001/devices/1" ^
  -H "Authorization: Bearer %TOKEN%"
```

### 8. Update Device Status
```bash
curl -X PUT "http://localhost:8001/devices/1/status" ^
  -H "Authorization: Bearer %TOKEN%" ^
  -H "Content-Type: application/json" ^
  -d "{\"status\":\"offline\"}"
```

### 9. Delete Device
```bash
curl -X DELETE "http://localhost:8001/devices/1" ^
  -H "Authorization: Bearer %TOKEN%"
```

### 10. Execute Command
```bash
curl -X POST "http://localhost:8001/commands/" ^
  -H "Authorization: Bearer %TOKEN%" ^
  -H "Content-Type: application/json" ^
  -d "{\"command\":\"dir\",\"device_id\":1}"
```

### 11. List Commands
```bash
curl -X GET "http://localhost:8001/commands/" ^
  -H "Authorization: Bearer %TOKEN%"
```

### 12. Update Command Status
```bash
curl -X PUT "http://localhost:8001/commands/1/status" ^
  -H "Authorization: Bearer %TOKEN%" ^
  -H "Content-Type: application/json" ^
  -d "{\"status\":\"completed\",\"result\":\"Command executed successfully\"}"
```

---

## 🐍 Test APIs with Python

### Complete Python Testing Script

Create a new file: `test_api.py`

```python
import requests
import json
from typing import Dict, Optional

BASE_URL = "http://localhost:8001"

class APITester:
    def __init__(self):
        self.token: Optional[str] = None
        self.user_id: Optional[int] = None
        self.device_id: Optional[int] = None
    
    def test_health(self):
        """Test health endpoint"""
        print("\n" + "="*50)
        print("1. Testing Health Check")
        print("="*50)
        
        response = requests.get(f"{BASE_URL}/")
        print(f"Status: {response.status_code}")
        print(f"Response: {response.json()}")
        return response.status_code == 200
    
    def test_register(self, name: str, email: str, password: str):
        """Register new user"""
        print("\n" + "="*50)
        print("2. Testing User Registration")
        print("="*50)
        
        data = {
            "name": name,
            "email": email,
            "password": password
        }
        
        response = requests.post(f"{BASE_URL}/auth/register", json=data)
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        
        if response.status_code == 200:
            self.user_id = result.get("user_id")
            return True
        return False
    
    def test_login(self, email: str, password: str):
        """Login user and get token"""
        print("\n" + "="*50)
        print("3. Testing User Login")
        print("="*50)
        
        data = {
            "username": email,
            "password": password
        }
        
        response = requests.post(f"{BASE_URL}/auth/login", data=data)
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        
        if response.status_code == 200:
            self.token = result.get("access_token")
            self.user_id = result.get("user_id")
            print(f"\n✅ Token obtained: {self.token[:50]}...")
            return True
        return False
    
    def get_headers(self) -> Dict:
        """Get authorization headers"""
        return {
            "Authorization": f"Bearer {self.token}",
            "Content-Type": "application/json"
        }
    
    def test_get_current_user(self):
        """Get current user info"""
        print("\n" + "="*50)
        print("4. Testing Get Current User")
        print("="*50)
        
        response = requests.get(f"{BASE_URL}/auth/me", headers=self.get_headers())
        print(f"Status: {response.status_code}")
        print(f"Response: {json.dumps(response.json(), indent=2)}")
        return response.status_code == 200
    
    def test_create_device(self, device_name: str, os: str):
        """Create new device"""
        print("\n" + "="*50)
        print("5. Testing Create Device")
        print("="*50)
        
        data = {
            "device_name": device_name,
            "os": os
        }
        
        response = requests.post(
            f"{BASE_URL}/devices/",
            headers=self.get_headers(),
            json=data
        )
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        
        if response.status_code == 200:
            self.device_id = result.get("id")
            return True
        return False
    
    def test_list_devices(self):
        """List all devices"""
        print("\n" + "="*50)
        print("6. Testing List Devices")
        print("="*50)
        
        response = requests.get(f"{BASE_URL}/devices/", headers=self.get_headers())
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        return response.status_code == 200
    
    def test_get_device(self, device_id: int):
        """Get specific device"""
        print("\n" + "="*50)
        print("7. Testing Get Specific Device")
        print("="*50)
        
        response = requests.get(
            f"{BASE_URL}/devices/{device_id}",
            headers=self.get_headers()
        )
        print(f"Status: {response.status_code}")
        print(f"Response: {json.dumps(response.json(), indent=2)}")
        return response.status_code == 200
    
    def test_update_device_status(self, device_id: int, status: str):
        """Update device status"""
        print("\n" + "="*50)
        print("8. Testing Update Device Status")
        print("="*50)
        
        data = {"status": status}
        
        response = requests.put(
            f"{BASE_URL}/devices/{device_id}/status",
            headers=self.get_headers(),
            json=data
        )
        print(f"Status: {response.status_code}")
        print(f"Response: {json.dumps(response.json(), indent=2)}")
        return response.status_code == 200
    
    def test_execute_command(self, command: str, device_id: int):
        """Execute command"""
        print("\n" + "="*50)
        print("9. Testing Execute Command")
        print("="*50)
        
        data = {
            "command": command,
            "device_id": device_id
        }
        
        response = requests.post(
            f"{BASE_URL}/commands/",
            headers=self.get_headers(),
            json=data
        )
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        
        if response.status_code == 200:
            return result.get("id")
        return None
    
    def test_list_commands(self):
        """List all commands"""
        print("\n" + "="*50)
        print("10. Testing List Commands")
        print("="*50)
        
        response = requests.get(f"{BASE_URL}/commands/", headers=self.get_headers())
        print(f"Status: {response.status_code}")
        result = response.json()
        print(f"Response: {json.dumps(result, indent=2)}")
        return response.status_code == 200
    
    def test_update_command_status(self, command_id: int, status: str, result: str):
        """Update command status"""
        print("\n" + "="*50)
        print("11. Testing Update Command Status")
        print("="*50)
        
        data = {
            "status": status,
            "result": result
        }
        
        response = requests.put(
            f"{BASE_URL}/commands/{command_id}/status",
            headers=self.get_headers(),
            json=data
        )
        print(f"Status: {response.status_code}")
        print(f"Response: {json.dumps(response.json(), indent=2)}")
        return response.status_code == 200
    
    def run_all_tests(self):
        """Run all tests in sequence"""
        print("\n" + "🚀 "*20)
        print("NEURODESK AI - API TEST SUITE")
        print("🚀 "*20)
        
        # Test health
        self.test_health()
        
        # Register
        self.test_register("John Doe", "john@example.com", "password123")
        
        # Login
        self.test_login("john@example.com", "password123")
        
        # Get current user
        self.test_get_current_user()
        
        # Create device
        self.test_create_device("My Desktop", "Windows")
        
        # List devices
        self.test_list_devices()
        
        # Get specific device
        if self.device_id:
            self.test_get_device(self.device_id)
            
            # Update device status
            self.test_update_device_status(self.device_id, "offline")
            
            # Execute command
            command_id = self.test_execute_command("dir", self.device_id)
            
            # List commands
            self.test_list_commands()
            
            # Update command status
            if command_id:
                self.test_update_command_status(command_id, "completed", "Command executed successfully")
        
        print("\n" + "✅ "*20)
        print("ALL TESTS COMPLETED!")
        print("✅ "*20 + "\n")

if __name__ == "__main__":
    tester = APITester()
    tester.run_all_tests()
```

### Run the Test Script

```bash
python test_api.py
```

**Expected Output:**
```
==================================================
1. Testing Health Check
==================================================
Status: 200
Response: {"message": "NeuroDesk Ai Backend Running"}

==================================================
2. Testing User Registration
==================================================
Status: 200
Response: {
  "message": "User registered successfully",
  "user_id": 1,
  "email": "john@example.com"
}

[... more test results ...]
```

---

## 📮 Test with Postman (GUI)

### Step 1: Import API
1. Download Postman from https://www.postman.com/
2. Create new Collection: "NeuroDesk Ai"
3. Create new requests

### Step 2: Create Requests

**1. Register**
- Method: POST
- URL: `http://localhost:8001/auth/register`
- Headers: `Content-Type: application/json`
- Body:
```json
{
  "name": "John Doe",
  "email": "john@example.com",
  "password": "password123"
}
```

**2. Login**
- Method: POST
- URL: `http://localhost:8001/auth/login`
- Headers: `Content-Type: application/x-www-form-urlencoded`
- Body:
```
username=john@example.com
password=password123
```

**3. Get Me** (Protected)
- Method: GET
- URL: `http://localhost:8001/auth/me`
- Headers: `Authorization: Bearer {TOKEN}`

**4. Create Device** (Protected)
- Method: POST
- URL: `http://localhost:8001/devices/`
- Headers: `Authorization: Bearer {TOKEN}`
- Body:
```json
{
  "device_name": "My Desktop",
  "os": "Windows"
}
```

**5. List Devices** (Protected)
- Method: GET
- URL: `http://localhost:8001/devices/`
- Headers: `Authorization: Bearer {TOKEN}`

**6. Execute Command** (Protected)
- Method: POST
- URL: `http://localhost:8001/commands/`
- Headers: `Authorization: Bearer {TOKEN}`
- Body:
```json
{
  "command": "dir",
  "device_id": 1
}
```

---

## 🔗 WebSocket Testing

### Test WebSocket with Python

Create file: `test_websocket.py`

```python
import asyncio
import websockets
import json

async def test_websocket():
    uri = "ws://localhost:8001/ws/1"
    
    print("Connecting to WebSocket...")
    async with websockets.connect(uri) as websocket:
        print("✅ Connected!")
        
        # Send message
        message = {
            "type": "status_update",
            "status": "active"
        }
        
        await websocket.send(json.dumps(message))
        print(f"📤 Sent: {message}")
        
        # Receive response
        response = await websocket.recv()
        print(f"📥 Received: {response}")
        
        # Send heartbeat
        await websocket.send(json.dumps({"type": "heartbeat"}))
        print("💓 Sent heartbeat")
        
        # Receive pong
        pong = await websocket.recv()
        print(f"📥 Received pong: {pong}")

asyncio.run(test_websocket())
```

Run it:
```bash
pip install websockets
python test_websocket.py
```

---

## 📊 API Endpoints Summary

| Method | Endpoint | Protected | Purpose |
|--------|----------|-----------|---------|
| GET | `/` | ❌ | Health check |
| POST | `/auth/register` | ❌ | Register user |
| POST | `/auth/login` | ❌ | Login user |
| GET | `/auth/me` | ✅ | Get current user |
| POST | `/devices/` | ✅ | Create device |
| GET | `/devices/` | ✅ | List devices |
| GET | `/devices/{id}` | ✅ | Get device |
| PUT | `/devices/{id}/status` | ✅ | Update status |
| DELETE | `/devices/{id}` | ✅ | Delete device |
| POST | `/commands/` | ✅ | Execute command |
| GET | `/commands/` | ✅ | List commands |
| PUT | `/commands/{id}/status` | ✅ | Update command |
| WS | `/ws/{device_id}` | ✅ | WebSocket |

---

## ✅ Quick Checklist

- [ ] Start the server: `python run.py`
- [ ] Check health: http://localhost:8001/
- [ ] Open API docs: http://localhost:8001/docs
- [ ] Register a user
- [ ] Login and save token
- [ ] Create a device
- [ ] Execute a command
- [ ] Test WebSocket connection
- [ ] Check all responses

---

## 🆘 Troubleshooting

**Server won't start:**
```bash
# Check port 8001 is free
netstat -ano | findstr :8001

# Try different port - edit run.py and change port
```

**Token errors:**
```bash
# Make sure you're using the token from login response
# Token format: Authorization: Bearer {TOKEN}
```

**Database errors:**
```bash
# Delete neurodesk.db and restart server
# It will recreate tables automatically
del neurodesk.db
```

**CORS errors:**
```bash
# Add CORS middleware to main.py
from fastapi.middleware.cors import CORSMiddleware

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)
```

---

## 🎯 Next Steps

1. ✅ Start server
2. ✅ Test all endpoints
3. ✅ Verify responses
4. ✅ Now you're ready to build!

**Your API is ready to go!** 🚀
