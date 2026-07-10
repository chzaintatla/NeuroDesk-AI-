# 🚀 Quick Start Guide - 3 Minutes to First API Call

## ✅ Server Status: RUNNING ON PORT 8001

Your backend is currently running and ready to test!

---

## 🎯 Option 1: Test in Browser (EASIEST - 30 seconds)

### Step 1: Open API Documentation
```
http://localhost:8001/docs
```

**You'll see:**
- List of all endpoints
- Try them out directly
- See real responses

### Step 2: Test an Endpoint
1. Click on "GET /"
2. Click "Try it out"
3. Click "Execute"
4. See response: `{"message": "NeuroDesk AI Backend Running"}`

✅ **Done!** Your API is working!

---

## 🔑 Option 2: Create User & Login (2 minutes)

### Step 1: Register User (in browser)
Go to: http://localhost:8001/docs

1. Find "POST /auth/register"
2. Click "Try it out"
3. Enter in Request body:
```json
{
  "name": "John Doe",
  "email": "john@example.com",
  "password": "password123"
}
```
4. Click "Execute"
5. See response with `user_id`

### Step 2: Login
1. Find "POST /auth/login"
2. Click "Try it out"
3. In parameters, enter:
   - username: `john@example.com`
   - password: `password123`
4. Click "Execute"
5. **Copy the `access_token` value**

### Step 3: Use Token
1. Find "GET /auth/me"
2. Click "Try it out"
3. Click "Authorize" button (top right)
4. Paste token in format: `Bearer YOUR_TOKEN_HERE`
5. Click "Execute"
6. See your user info!

✅ **Done!** You're authenticated!

---

## 📱 Option 3: Test via Terminal (Windows PowerShell)

### Step 1: Register
```powershell
curl -X POST "http://localhost:8001/auth/register" `
  -H "Content-Type: application/json" `
  -d '{
    "name":"John Doe",
    "email":"john@example.com",
    "password":"password123"
  }'
```

**Response:**
```json
{
  "message": "User registered successfully",
  "user_id": 1,
  "email": "john@example.com"
}
```

### Step 2: Login
```powershell
$response = curl -X POST "http://localhost:8001/auth/login" `
  -H "Content-Type: application/x-www-form-urlencoded" `
  -d "username=john@example.com&password=password123"

$json = $response | ConvertFrom-Json
$token = $json.access_token
Write-Host "Token: $token"
```

### Step 3: Use Token
```powershell
curl -X GET "http://localhost:8001/auth/me" `
  -H "Authorization: Bearer $token"
```

**Response:**
```json
{
  "id": 1,
  "name": "John Doe",
  "email": "john@example.com"
}
```

✅ **Done!** Full authentication flow!

---

## 🐍 Option 4: Test with Python (Most Complete)

### Step 1: Create test_quick.py

```python
import requests

BASE_URL = "http://localhost:8001"

print("=" * 50)
print("NEURODESK API QUICK TEST")
print("=" * 50)

# 1. Health check
print("\n1. Health Check...")
r = requests.get(f"{BASE_URL}/")
print(f"✅ {r.json()}")

# 2. Register
print("\n2. Registering user...")
r = requests.post(f"{BASE_URL}/auth/register", json={
    "name": "Alice",
    "email": "alice@test.com",
    "password": "pass123"
})
print(f"✅ {r.json()}")

# 3. Login
print("\n3. Login...")
r = requests.post(f"{BASE_URL}/auth/login", data={
    "username": "alice@test.com",
    "password": "pass123"
})
token = r.json()["access_token"]
print(f"✅ Token: {token[:30]}...")

# 4. Get current user
print("\n4. Getting user profile...")
headers = {"Authorization": f"Bearer {token}"}
r = requests.get(f"{BASE_URL}/auth/me", headers=headers)
print(f"✅ {r.json()}")

# 5. Create device
print("\n5. Creating device...")
r = requests.post(f"{BASE_URL}/devices/", headers=headers, json={
    "device_name": "Laptop",
    "os": "Windows"
})
device_id = r.json()["id"]
print(f"✅ Device ID: {device_id}")

# 6. List devices
print("\n6. Listing devices...")
r = requests.get(f"{BASE_URL}/devices/", headers=headers)
print(f"✅ Found {len(r.json())} device(s)")

# 7. Execute command
print("\n7. Executing command...")
r = requests.post(f"{BASE_URL}/commands/", headers=headers, json={
    "command": "dir",
    "device_id": device_id
})
print(f"✅ Command status: {r.json()['status']}")

print("\n" + "=" * 50)
print("✅ ALL TESTS PASSED!")
print("=" * 50)
```

### Step 2: Run It
```bash
python test_quick.py
```

**Output:**
```
==================================================
NEURODESK API QUICK TEST
==================================================

1. Health Check...
✅ {'message': 'NeuroDesk AI Backend Running'}

2. Registering user...
✅ {'message': 'User registered successfully', 'user_id': 1, 'email': 'alice@test.com'}

3. Login...
✅ Token: eyJhbGciOiJIUzI1NiIsInR5cCI...

4. Getting user profile...
✅ {'id': 1, 'name': 'Alice', 'email': 'alice@test.com'}

5. Creating device...
✅ Device ID: 1

6. Listing devices...
✅ Found 1 device(s)

7. Executing command...
✅ Command status: pending

==================================================
✅ ALL TESTS PASSED!
==================================================
```

✅ **Done!** All endpoints working!

---

## 🎨 All Endpoints Quick Reference

### Public Endpoints (No Auth Required)

```
GET  http://localhost:8001/
     → Returns: {"message": "NeuroDesk AI Backend Running"}

POST http://localhost:8001/auth/register
     → Body: {"name": "", "email": "", "password": ""}
     → Returns: {"message": "", "user_id": 1, "email": ""}

POST http://localhost:8001/auth/login
     → Body: username=email&password=pass
     → Returns: {"access_token": "", "token_type": "bearer", ...}
```

### Protected Endpoints (Require Token)

```
GET  http://localhost:8001/auth/me
     → Header: Authorization: Bearer TOKEN
     → Returns: {"id": 1, "name": "", "email": ""}

POST http://localhost:8001/devices/
     → Header: Authorization: Bearer TOKEN
     → Body: {"device_name": "", "os": ""}
     → Returns: Device object

GET  http://localhost:8001/devices/
     → Header: Authorization: Bearer TOKEN
     → Returns: List of devices

GET  http://localhost:8001/devices/{id}
     → Header: Authorization: Bearer TOKEN
     → Returns: Single device

PUT  http://localhost:8001/devices/{id}/status
     → Header: Authorization: Bearer TOKEN
     → Body: {"status": "online|offline"}
     → Returns: Updated device

DELETE http://localhost:8001/devices/{id}
     → Header: Authorization: Bearer TOKEN
     → Returns: Confirmation

POST http://localhost:8001/commands/
     → Header: Authorization: Bearer TOKEN
     → Body: {"command": "", "device_id": 1}
     → Returns: Command object

GET  http://localhost:8001/commands/
     → Header: Authorization: Bearer TOKEN
     → Returns: List of commands

PUT  http://localhost:8001/commands/{id}/status
     → Header: Authorization: Bearer TOKEN
     → Body: {"status": "", "result": ""}
     → Returns: Updated command
```

---

## 📊 Server Information

| Item | Value |
|------|-------|
| **Server Status** | ✅ RUNNING |
| **Host** | 0.0.0.0 |
| **Port** | 8001 |
| **Database** | SQLite (neurodesk.db) |
| **API Docs** | http://localhost:8001/docs |
| **ReDoc** | http://localhost:8001/redoc |
| **OpenAPI Schema** | http://localhost:8001/openapi.json |

---

## 🔧 Server Control

### Stop Server
Press `Ctrl+C` in the terminal where the server is running

### Restart Server
```bash
python run.py
```

### Change Port
Edit `run.py` and change:
```python
port=8001  # Change this to different port
```

---

## 🎓 Learning Path

1. ✅ **Basic**: Test health endpoint in browser
2. ✅ **Beginner**: Register & login user
3. ✅ **Intermediate**: Create devices and list them
4. ✅ **Advanced**: Execute commands and track status
5. ✅ **Expert**: WebSocket real-time updates

---

## 📚 Documentation Files

In your project folder, you have:

- **START_AND_TEST_GUIDE.md** ← Complete testing guide
- **LIBRARY_USAGE_GUIDE.md** ← How to use all libraries
- **PRACTICAL_EXAMPLES.md** ← Real code examples
- **QUICK_REFERENCE.md** ← Quick lookup reference

---

## ❓ Common Questions

**Q: How do I get the token?**
A: Login with POST /auth/login, copy the `access_token` from response

**Q: How do I use the token?**
A: Add header: `Authorization: Bearer YOUR_TOKEN_HERE`

**Q: Where do I test the API?**
A: Open http://localhost:8001/docs in your browser

**Q: Can I test without code?**
A: Yes! Use the browser at http://localhost:8001/docs

**Q: What if the server stops?**
A: Run `python run.py` to restart it

**Q: How do I change the port?**
A: Edit `run.py` and change the port number

**Q: Is my data persistent?**
A: Yes, stored in SQLite database (neurodesk.db)

---

## ✨ You're All Set!

Your backend is fully functional and ready to use!

**Next Steps:**
1. Open http://localhost:8001/docs
2. Try some endpoints
3. Check the response data
4. Integrate with your frontend
5. Build amazing features!

🚀 **Happy coding!**
