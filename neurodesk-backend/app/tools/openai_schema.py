"""The Tool Registry as OpenAI function-calling tools.

Nothing here adds a tool: every function is a registered tool (app/tools/registry.py), with its JSON schema derived
from the registry's own parameter descriptions. OpenAI function names cannot contain "." so "app.open" is sent as
"app__open"; `to_registry_name` maps it back. Three extra functions are not PC actions: ask_user, cannot_do (impossible
or unsafe request) - they are how the model asks or declines. Arguments are validated here against the schema before
registry.build() validates the values again; nothing the model returns is ever run as code.
"""

import re
from typing import Dict, List, Optional, Tuple

from app.tools import registry

META_TOOLS = ("ask_user", "cannot_do")
_ENUM = re.compile(r"^(?P<e>[A-Za-z0-9_]+(?:\|[A-Za-z0-9_]*)+)(?:\s|\(|$)")


def to_function_name(name: str) -> str:
    return name.replace(".", "__")


def to_registry_name(fn: str) -> str:
    return fn.replace("__", ".")


def _prop(desc: str) -> dict:
    text = desc.lstrip("*").strip()
    m = _ENUM.match(text)
    if m:
        vals = [v for v in m.group("e").split("|") if v]
        if len(vals) >= 2:
            return {"type": "string", "enum": vals, "description": text}
    low = text.lower()
    if low.startswith("number") or low in ("line number",) or "number of results" in low or low.startswith("how many"):
        return {"type": "number", "description": text}
    if low.startswith("true to") or "(default true)" in low:
        return {"type": "boolean", "description": text}
    return {"type": "string", "description": text}


def _function(t: "registry.Tool") -> dict:
    props = {k: _prop(v) for k, v in t.params.items() if v}
    props.update({k: {"type": "string"} for k in t.params if k not in props})
    return {
        "type": "function",
        "function": {
            "name": to_function_name(t.name),
            "description": f"{t.description} (risk: {t.risk})"[:900],
            "parameters": {
                "type": "object",
                "properties": props,
                "required": t.required(),
                "additionalProperties": False,
            },
        },
    }


def meta_functions() -> List[dict]:
    return [
        {
            "type": "function",
            "function": {
                "name": "ask_user",
                "description": "Ask ONE short clarifying question when the request is ambiguous and no interpretation is clearly most likely.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "question": {"type": "string"},
                        "options": {"type": "array", "items": {"type": "string"}},
                    },
                    "required": ["question"],
                    "additionalProperties": False,
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "cannot_do",
                "description": "Decline: the request is impossible with the available tools (kind=unsupported) or is to harm/spy on others' systems "
                "or switch off this PC's protections (kind=unsafe).",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "kind": {"type": "string", "enum": ["unsupported", "unsafe"]},
                        "reason": {"type": "string"},
                        "alternative_tool": {
                            "type": "string",
                            "description": "a registry tool name that offers a real alternative, or empty",
                        },
                    },
                    "required": ["kind", "reason"],
                    "additionalProperties": False,
                },
            },
        },
    ]


_cache: Optional[List[dict]] = None


def all_tools() -> List[dict]:
    """Every registered tool plus the two meta functions. Built once (the registry is static), so the prompt prefix stays
    identical between calls and OpenAI's prompt cache applies."""
    global _cache
    if _cache is None:
        _cache = [_function(t) for t in registry._T] + meta_functions()
    return _cache


def validate(fn_name: str, args: Optional[dict]) -> Tuple[Optional[dict], Optional[str]]:
    """(clean arguments, None) for a registered tool call, or (None, why not). Checks names, required, types and enums."""
    if args is None:
        return None, "the arguments were not a JSON object"
    tool = registry.get(to_registry_name(fn_name))
    if tool is None:
        return None, f"there is no tool called {fn_name}"
    schema = _function(tool)["function"]["parameters"]["properties"]
    clean: Dict[str, object] = {}
    for k, v in args.items():
        if k not in schema:
            return None, f"{tool.name} has no argument '{k}'"
        spec = schema[k]
        if v is None or v == "":
            continue
        if spec["type"] == "number":
            if isinstance(v, bool) or not isinstance(v, (int, float, str)):
                return None, f"'{k}' must be a number"
            try:
                v = float(v)
            except ValueError:
                return None, f"'{k}' must be a number"
            v = int(v) if v == int(v) else v
        elif spec["type"] == "boolean":
            if not isinstance(v, (bool, str)):
                return None, f"'{k}' must be true or false"
        elif not isinstance(v, (str, int, float)) or isinstance(v, bool):
            return None, f"'{k}' must be text"
        if "enum" in spec and str(v).lower() not in spec["enum"]:
            return None, f"'{k}' must be one of {', '.join(spec['enum'])}"
        clean[k] = v
    for k in tool.required():
        if k not in clean:
            return None, f"{tool.name} needs '{k}'"
    return clean, None
