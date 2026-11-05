import os

os.environ["NEURODESK_AGENT_KEY"] = "test-agent-key"

from fastapi.testclient import TestClient  # noqa: E402

_init = TestClient.__init__


def _init_with_key(self, *args, **kwargs):
    """Every test client carries the agent key, as the NeuroDesk apps do."""
    headers = dict(kwargs.pop("headers", None) or {})
    headers.setdefault("X-NeuroDesk-Key", "test-agent-key")
    _init(self, *args, headers=headers, **kwargs)


TestClient.__init__ = _init_with_key
