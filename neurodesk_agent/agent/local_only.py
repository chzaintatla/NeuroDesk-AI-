"""Only the NeuroDesk apps on this PC may call the agent; web pages open in a browser on this PC may not.

The agent listens on 127.0.0.1, but a page in the user's browser can still send requests to 127.0.0.1
(a "no-cors" POST needs no permission and the agent would run it). Browsers always add an Origin header
to such requests, and the NeuroDesk apps (Flutter's HTTP client, Python's requests) never do, so any
request with an Origin is refused. The Host header must also be the loopback address, which stops a
site that points its own domain at 127.0.0.1 (DNS rebinding).
"""
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import JSONResponse

_LOCAL_HOSTS = {"127.0.0.1", "localhost", "[::1]"}


class LocalOnlyMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        host = (request.headers.get("host") or "").rsplit(":", 1)[0].lower()
        if host not in _LOCAL_HOSTS:
            return JSONResponse({"detail": "Only local requests are accepted."}, status_code=403)
        if request.headers.get("origin") or request.headers.get("sec-fetch-site") in ("cross-site", "same-site"):
            return JSONResponse({"detail": "Requests from web pages are not accepted."}, status_code=403)
        return await call_next(request)
