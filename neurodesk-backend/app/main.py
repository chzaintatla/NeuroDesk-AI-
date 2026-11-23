import logging
import asyncio
import json
from contextlib import asynccontextmanager
from typing import Optional
from fastapi import FastAPI, WebSocket, WebSocketDisconnect, status
from fastapi.middleware.cors import CORSMiddleware
from app.api import remote as remote_api
from app.api import portal as portal_api, portal_admin as portal_admin_api, portal_extra as portal_extra_api
from app.api import (
    email_digest as email_digest_api,
    understanding as understanding_api,
    form_automation,
    terminal,
    applications,
    email_accounts,
    avatar,
    pairing,
    conversations,
    flows,
    schedules,
    quick_actions,
    auth,
    commands,
    devices,
    automation,
    screen,
    system,
    email,
    workflows,
    memory,
    notifications,
    habits,
    task_executions,
    agent,
    chat,
    files,
    permissions,
    preferences,
    support,
)
from app.core.config import settings
from app.core.security import decode_access_token
from app.database.db import Base, engine, SessionLocal
from app.database.migrate import add_missing_columns
from app.database import migrations
from app.database.models import User, Device
from app.websocket.manager import manager
from app.websocket.protocol import build_message
from app.services.dispatch_service import redeliver_pending
from app.services import permission_routing
from app.services.permission_routing import OriginMiddleware
from app.services import dispatch_service, sweeper
from app.services import conversation_service, device_state_service, presence_service

from app.core import log_redaction

log_redaction.install()  # no tokens or passwords in the server logs (the WebSocket URL carries ?token=)

Base.metadata.create_all(bind=engine)
add_missing_columns(engine)  # older additive columns, kept for databases from before versioned migrations
migrations.upgrade(engine)  # versioned changes: app/database/alembic/versions

_seed_db = SessionLocal()
try:
    from app.services import portal_seed

    portal_seed.seed(_seed_db)  # first run only: starter plans and the user guide
finally:
    _seed_db.close()


def _refresh_understanding() -> None:
    from app.understanding import capabilities, learning

    db = SessionLocal()
    try:
        capabilities.sync_to_db(db)
        learning.purge_old(db)
    except Exception:
        logging.getLogger("neurodesk.understanding").exception("could not refresh the capability documents")
    finally:
        db.close()


@asynccontextmanager
async def lifespan(_app):
    log_redaction.install()  # again: Uvicorn sets up its log handlers after importing the app
    task = asyncio.create_task(schedules.scheduler_loop())  # runs due schedules in the background
    sweeper_task = asyncio.create_task(sweeper.sweeper_loop())  # expires old approval questions, times out stuck tasks
    _refresh_understanding()  # capability documents follow the Tool Registry; old interpretations are deleted
    try:
        yield
    finally:
        task.cancel()
        sweeper_task.cancel()


app = FastAPI(title="NeuroDesk Ai", version="1.0.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=[o.strip() for o in settings.CORS_ORIGINS.split(",") if o.strip() and o.strip() != "*"],
    allow_credentials=False,  # sign-in is a bearer token, never a cookie
    allow_methods=["*"],
    allow_headers=["*"],
)
app.add_middleware(OriginMiddleware)  # where the app says a task was started (X-ND-* headers), for approval routing

app.include_router(auth.router)
app.include_router(commands.router)
app.include_router(conversations.router)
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
app.include_router(permissions.router)
app.include_router(quick_actions.router)
app.include_router(schedules.router)
app.include_router(flows.router)
app.include_router(pairing.router)
app.include_router(avatar.router)
app.include_router(preferences.router)
app.include_router(support.router)
app.include_router(email_accounts.router)
app.include_router(email_digest_api.router)
app.include_router(applications.router)
app.include_router(terminal.router)
app.include_router(form_automation.router)
app.include_router(understanding_api.router)
app.include_router(remote_api.router)
app.include_router(portal_api.router)
app.include_router(portal_admin_api.router)
app.include_router(portal_extra_api.router)
app.include_router(remote_api.ws_router)

# Only the server may originate these. A client socket that could send them would skip the permission engine (a forged
# task.execute runs on the PC unasked), lift Emergency Stop, or fake a remote session or an approval.
_SERVER_ONLY = ("task.execute", "agent.", "permission.", "pairing.", "remote_view.", "remote_desktop.")


def _authenticate_ws(token: Optional[str], device_id: int, device_token: Optional[str] = None) -> bool:
    """Every socket must present either a valid JWT (?token=) for the user who owns this device_id, or the PC's
    own credential from QR pairing (?device_token=). A revoked PC is refused either way — otherwise anyone who
    guesses a device_id could attach to its channel and see/inject task/permission traffic."""
    db = SessionLocal()
    try:
        if device_token:
            return pairing.device_for_token(db, device_id, device_token) is not None
        if not token:
            return False
        payload = decode_access_token(token)
        if not payload or not payload.get("sub"):
            return False
        user = db.query(User).filter(User.email == payload["sub"]).first()
        if not user:
            return False
        device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
        return device is not None and device.revoked_at is None
    finally:
        db.close()


@app.websocket("/ws/{device_id}")
async def websocket_endpoint(
    websocket: WebSocket,
    device_id: int,
    token: Optional[str] = None,
    client: str = "unknown",
    device_token: Optional[str] = None,
):
    """One socket per device carries every message type — commands, permission
    prompts, task results, heartbeats — each wrapped in the common envelope
    from app.websocket.protocol (message_id/type/task_id/timestamp/payload).
    Requires ?token=<JWT> for a user who owns device_id."""
    if not _authenticate_ws(token, device_id, device_token):
        await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
        return

    await manager.connect(websocket, device_id, client=client)
    is_pc = client != "mobile"
    try:
        if is_pc:
            db = SessionLocal()
            try:
                await presence_service.connected(db, device_id)
            finally:
                db.close()
        if client == "mobile":
            # Tell the desktop its phone just connected (the desktop moves on to the dashboard).
            await manager.send_to_kind(
                build_message("peer.connected", {"client": "mobile"}), device_id, "desktop", "unknown"
            )
        elif client == "desktop":
            if manager.has_mobile(device_id):
                await websocket.send_text(json.dumps(build_message("peer.connected", {"client": "mobile"})))
            db = SessionLocal()
            try:
                if not presence_service.is_locked(db, device_id):
                    await redeliver_pending(db, device_id, websocket)
                    # the app list: found again when the PC connects and it is missing or older than a day
                    from app.services import app_inventory_service

                    await app_inventory_service.refresh_if_stale(db, device_id)
            except Exception:
                logging.getLogger(__name__).exception("app list refresh on connect failed")
            finally:
                db.close()
        # an app that was closed or restarted is shown the approval questions still open for it (from the database)
        if client in ("mobile", "desktop"):
            db = SessionLocal()
            try:
                await permission_routing.redeliver_open(db, device_id, client, websocket)
            except Exception:
                logging.getLogger(__name__).exception("re-sending open approval requests failed")
            finally:
                db.close()
        while True:
            raw = await websocket.receive_text()
            try:
                msg = json.loads(raw)
                msg_type = msg.get("type", "")
                payload = msg.get("payload", {}) or {}
                task_id = msg.get("task_id")

                if msg_type == "task.result":
                    # Desktop reporting execution result back — broadcast to all connections for this device
                    if payload.get("file_id") and client != "mobile":
                        # a file came with it (a screenshot): keep it on the saved result, so a reopened chat shows it
                        db = SessionLocal()
                        try:
                            conversation_service.attach_file(
                                db,
                                payload.get("command_id"),
                                device_id,
                                str(payload["file_id"]),
                                str(payload.get("file_name") or "file"),
                            )
                        finally:
                            db.close()
                    await manager.send_to_device(
                        build_message(
                            "task.result",
                            {**payload, "device_id": device_id},
                            task_id=task_id,
                        ),
                        device_id,
                    )
                elif msg_type == "device.state" and client != "mobile":
                    # the PC reporting what is open on it, and whether its Windows session is locked
                    db = SessionLocal()
                    try:
                        reported = payload.get("state") or {}
                        keys = {
                            "active_application",
                            "open_applications",
                            "workspace",
                            "active_window",
                            "open_file",
                            "terminal",
                            "last_folder",
                            "last_file",
                            "last_url",
                            "agent_version",
                        }
                        state = device_state_service.merge_state(
                            db, device_id, {k: v for k, v in reported.items() if k in keys}
                        )
                        if reported.get("session") in ("locked", "unlocked"):
                            if await presence_service.session_changed(db, device_id, reported["session"]):
                                await redeliver_pending(db, device_id, websocket)  # unlocked: run what was waiting
                            state = device_state_service.get_state(db, device_id)
                    finally:
                        db.close()
                    await manager.send_to_device(
                        build_message("device.state", {"device_id": device_id, "state": state}), device_id
                    )
                elif msg_type == "heartbeat":
                    if is_pc:
                        db = SessionLocal()
                        try:
                            await presence_service.heartbeat(db, device_id)
                        finally:
                            db.close()
                    await websocket.send_text(json.dumps(build_message("heartbeat", {"ack": True})))
                elif not isinstance(msg_type, str) or msg_type.startswith(_SERVER_ONLY):
                    await websocket.send_text(
                        json.dumps(build_message("error", {"detail": "That message can only come from the server."}))
                    )
                else:
                    # Forward as-is to the same device channel (mobile <-> desktop on the same device_id)
                    await manager.send_to_device(msg, device_id)
            except json.JSONDecodeError:
                await websocket.send_text(json.dumps(build_message("error", {"detail": "invalid JSON", "raw": raw})))
    except WebSocketDisconnect:
        pass
    finally:
        # any way the socket ends (closed, network error, server error) it must stop counting as connected
        manager.disconnect(websocket, device_id)
        if is_pc:
            db = SessionLocal()
            try:
                await presence_service.disconnected(db, device_id)
                if not manager.has_desktop(device_id):
                    await dispatch_service.mark_interrupted(db, device_id)
            except Exception:
                pass
            finally:
                db.close()


@app.get("/")
def home():
    return {"message": "NeuroDesk Ai Backend Running", "version": "1.0.0"}


@app.get("/app/version")
def app_version():
    """The newest desktop app release, so the app can tell the user an update is available."""
    from app.core.config import settings

    return {"desktop": {"latest": settings.DESKTOP_LATEST_VERSION, "download_url": settings.DESKTOP_DOWNLOAD_URL}}


@app.get("/health")
def health():
    online = manager.online_device_ids()
    return {"status": "ok", "online_devices": online}
