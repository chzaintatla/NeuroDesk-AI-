"""Windows on the screen: any program's, not only the ones NeuroDesk knows."""
from agent.remote.platform_adapter import PlatformAdapter

ACTIONS = ("focus", "minimize", "maximize", "restore", "close", "resize", "move")


class WindowManager:
    def __init__(self, adapter: PlatformAdapter):
        self._os = adapter

    def list(self) -> dict:
        return {"windows": [w.as_dict() for w in self._os.windows()]}

    def switch(self, window_id: int) -> dict:
        return self._os.window_action(window_id, "focus")

    def act(self, e: dict) -> dict:
        args = {k: e[k] for k in ("width", "height", "monitor") if k in e}
        return self._os.window_action(e["window_id"], e["action"], **args)
