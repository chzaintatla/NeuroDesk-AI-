import json
from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from app.api import auth, commands, devices, automation, screen, system, email, workflows, memory, notifications, habits, task_executions, agent, chat, files
from app.database.db import Base, engine
from app.websocket.manager import manager

Base.metadata.create_all(bind=engine)

app = FastAPI(title="NeuroDesk AI", version="1.0.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(auth.router)
app.include_router(commands.router)
app.include_router(devices.router)
app.include_router(automation.router)
app.include_router(screen.router)
app.include_router(system.router)
app.include_router(email.router)
app.include_router(workflows.router)
app.include_router(memory.router)
app.include_router(notifications.router)
app.include_router(habits.router)
app.include_router(task_executions.router)
app.include_router(agent.router)
app.include_router(chat.router)
app.include_router(files.router)


@app.websocket("/ws/{device_id}")
async def websocket_endpoint(websocket: WebSocket, device_id: int):
    # Accept without user auth for simplicity; production should validate token via query param
    await manager.connect(websocket, device_id)
    try:
        while True:
            raw = await websocket.receive_text()
            try:
                msg = json.loads(raw)
                event = msg.get("event", "")

                if event == "command_result":
                    # Desktop reporting execution result back — broadcast to all connections for this device
                    await manager.send_to_device({
                        "event": "command_result",
                        "command_id": msg.get("command_id"),
                        "status": msg.get("status"),
                        "output": msg.get("output", ""),
                        "device_id": device_id,
                    }, device_id)
                elif event == "ping":
                    await websocket.send_text(json.dumps({"event": "pong"}))
                else:
                    # Forward raw message to same device channel (mobile → desktop on same device_id)
                    await manager.send_to_device(msg, device_id)
            except json.JSONDecodeError:
                # Plain text — echo back
                await websocket.send_text(json.dumps({"event": "echo", "data": raw}))
    except WebSocketDisconnect:
        manager.disconnect(websocket, device_id)


@app.get("/")
def home():
    return {"message": "NeuroDesk AI Backend Running", "version": "1.0.0"}


@app.get("/health")
def health():
    online = manager.online_device_ids()
    return {"status": "ok", "online_devices": online}
