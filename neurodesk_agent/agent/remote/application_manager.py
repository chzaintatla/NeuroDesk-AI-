"""Opening and closing programs. Everything in the Start menu can be opened; nothing has to be registered with NeuroDesk.
An app is opened by its id from the PC's own list, never by a path or command from the phone."""
from agent.remote.platform_adapter import PlatformAdapter, RemoteError


class ApplicationManager:
    def __init__(self, adapter: PlatformAdapter):
        self._os = adapter

    def list(self) -> dict:
        return {"apps": sorted(self._os.applications(), key=lambda a: a["name"].lower())[:1500]}

    def open(self, app_id=None, name=None) -> dict:
        if app_id:
            return self._os.launch(app_id)
        wanted = (name or "").strip().lower()
        apps = self._os.applications()
        hits = [a for a in apps if a["name"].lower() == wanted] or [a for a in apps if wanted and wanted in a["name"].lower()]
        if not hits:
            raise RemoteError("no_app", f"No installed app is called '{(name or '')[:40]}'.")
        return self._os.launch(min(hits, key=lambda a: len(a["name"]))["id"])

    def close(self, window_id=None, name=None) -> dict:
        """The app's own close, so it can still ask to save. It never ends a process."""
        if window_id:
            return self._os.window_action(window_id, "close")
        wanted = (name or "").strip().lower()
        windows = self._os.windows()
        hits = [w for w in windows if w.process.rsplit(".", 1)[0] == wanted] or [w for w in windows if wanted and wanted in w.title.lower()]
        if not hits:
            raise RemoteError("not_open", f"'{(name or '')[:40]}' is not open.")
        results = [self._os.window_action(w.id, "close") for w in hits]
        return {"closed": sum(1 for r in results if r.get("verified")), "windows": len(hits),
                "verified": all(r.get("verified") for r in results)}
