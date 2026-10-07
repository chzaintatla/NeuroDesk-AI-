import json
from typing import Dict, List
from fastapi import WebSocket


class ConnectionManager:
    def __init__(self):
        # device_id -> list of websockets
        self.active_connections: Dict[int, List[WebSocket]] = {}
        # user_id -> list of device_ids  (for broadcasting to all user devices)
        self.user_devices: Dict[int, List[int]] = {}
        # websocket -> "desktop" | "mobile" | "unknown" (older builds don't say)
        self.kinds: Dict[WebSocket, str] = {}

    async def connect(self, websocket: WebSocket, device_id: int, user_id: int = 0, client: str = "unknown"):
        await websocket.accept()
        self.kinds[websocket] = client if client in ("desktop", "mobile") else "unknown"
        self.active_connections.setdefault(device_id, []).append(websocket)
        if user_id:
            self.user_devices.setdefault(user_id, [])
            if device_id not in self.user_devices[user_id]:
                self.user_devices[user_id].append(device_id)

    def disconnect(self, websocket: WebSocket, device_id: int):
        self.kinds.pop(websocket, None)
        connections = self.active_connections.get(device_id, [])
        if websocket in connections:
            connections.remove(websocket)
        if not connections and device_id in self.active_connections:
            self.active_connections.pop(device_id)

    async def send_to_device(self, message: dict, device_id: int):
        """Send a JSON message to all connections for a specific device."""
        connections = self.active_connections.get(device_id, [])
        text = json.dumps(message)
        dead = []
        for conn in list(connections):
            try:
                await conn.send_text(text)
            except Exception:
                dead.append(conn)
        for d in dead:
            self.disconnect(d, device_id)

    async def send_personal_message(self, message: str, device_id: int):
        """Legacy: send raw string to a device."""
        connections = self.active_connections.get(device_id, [])
        for conn in list(connections):
            try:
                await conn.send_text(message)
            except Exception:
                pass

    async def broadcast_to_user(self, message: dict, user_id: int):
        """Broadcast to all devices belonging to a user."""
        device_ids = self.user_devices.get(user_id, [])
        for device_id in device_ids:
            await self.send_to_device(message, device_id)

    async def broadcast(self, message: str):
        """Broadcast raw string to all connections."""
        for connections in self.active_connections.values():
            for conn in list(connections):
                try:
                    await conn.send_text(message)
                except Exception:
                    pass

    def _of_kind(self, device_id: int, *kinds: str) -> List[WebSocket]:
        return [c for c in self.active_connections.get(device_id, []) if self.kinds.get(c, "unknown") in kinds]

    def has_desktop(self, device_id: int) -> bool:
        """True if something that can run tasks is connected. Builds that don't identify
        themselves ("unknown") count, so older apps are never wrongly reported offline."""
        return bool(self._of_kind(device_id, "desktop", "unknown"))

    def has_mobile(self, device_id: int) -> bool:
        return bool(self._of_kind(device_id, "mobile"))

    async def send_to_kind(self, message: dict, device_id: int, *kinds: str):
        text = json.dumps(message)
        for conn in self._of_kind(device_id, *kinds):
            try:
                await conn.send_text(text)
            except Exception:
                self.disconnect(conn, device_id)

    async def close_kind(self, device_id: int, *kinds: str, code: int = 1008):
        """Disconnects these kinds of client from a device (a revoked PC)."""
        for conn in self._of_kind(device_id, *kinds):
            try:
                await conn.close(code=code)
            except Exception:
                pass
            self.disconnect(conn, device_id)

    def is_device_online(self, device_id: int) -> bool:
        return bool(self.active_connections.get(device_id))

    def online_device_ids(self) -> list:
        return [did for did, conns in self.active_connections.items() if conns]


manager = ConnectionManager()
