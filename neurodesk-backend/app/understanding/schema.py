"""The validated shapes the understanding layer produces. Pydantic keeps the model's (and the rules') output honest:
anything else is dropped before it can reach the planner."""

from enum import Enum
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, Field, field_validator


class Outcome(str, Enum):
    SUPPORTED = "SUPPORTED"
    NEEDS_CLARIFICATION = "NEEDS_CLARIFICATION"
    MISSING_INPUT = "MISSING_INPUT"
    TEMPORARILY_UNAVAILABLE = "TEMPORARILY_UNAVAILABLE"
    UNSUPPORTED = "UNSUPPORTED"
    UNSAFE_OR_UNAUTHORIZED = "UNSAFE_OR_UNAUTHORIZED"


class Evidence(str, Enum):
    """Where a piece of context came from. Live state is checked against the running system; documentation was
    retrieved from stored text; inferred is the model's or the rules' reading; unknown is not available."""

    LIVE_SYSTEM = "live_system"
    DOCUMENTATION = "documentation"
    INFERRED = "inferred"
    UNKNOWN = "unknown"


# An extensible taxonomy: a new family is a new entry here and a rule in intent.py, not a new code path.
INTENTS = (
    "application.launch",
    "application.close",
    "application.control",
    "browser.automation",
    "file.management",
    "terminal.diagnostics",
    "device.power.shutdown",
    "device.power.restart",
    "device.power.sleep",
    "device.power.lock",
    "device.power.wake",
    "web.research",
    "form.automation",
    "communication.email",
    "question.answering",
    "task.status",
    "task.cancel",
    "task.repeat",
    "clarification",
    "unsupported",
    "unsafe",
    "general.conversation",
    "unknown",
)

IMPACTS = ("safe", "sensitive", "dangerous", "critical")


class SourceRef(BaseModel):
    source_id: str
    kind: str  # capability | example | troubleshooting | limitation | memory | conversation | live_state
    score: float = 0.0
    evidence: Evidence = Evidence.DOCUMENTATION


class ProposedAction(BaseModel):
    """A registry tool call. Never code: `tool` must be a registered tool and `arguments` plain values."""

    tool: str
    arguments: Dict[str, Any] = Field(default_factory=dict)


class StructuredIntent(BaseModel):
    original_message: str
    normalized_message: str
    intent: str = "unknown"
    intents: List[str] = Field(default_factory=list)
    entities: Dict[str, Any] = Field(default_factory=dict)
    target_resolution: Dict[str, Any] = Field(default_factory=dict)
    context: Dict[str, Any] = Field(default_factory=dict)
    confidence: float = 0.0
    feasibility: Outcome = Outcome.SUPPORTED
    impact: str = "safe"
    missing_information: List[str] = Field(default_factory=list)
    clarification_question: Optional[str] = None
    clarification_options: List[str] = Field(default_factory=list)
    capability_ids: List[str] = Field(default_factory=list)
    proposed_action: Optional[ProposedAction] = None
    permission_required: Optional[str] = (
        None  # the registry's risk level: what the Permission Engine will weigh; never an approval
    )
    reasoning_summary: str = ""
    subtasks: List[str] = Field(default_factory=list)
    alternatives: List[str] = Field(default_factory=list)
    response: Optional[str] = None  # what to tell the user when the request is not simply carried out
    resolved_text: Optional[str] = None  # the request restated with its references filled in, for the existing handlers
    sources: List[SourceRef] = Field(default_factory=list)
    retrieval_mode: str = "none"

    @field_validator("confidence")
    @classmethod
    def _clamp(cls, v: float) -> float:
        return max(0.0, min(1.0, float(v)))

    @field_validator("intent")
    @classmethod
    def _known_intent(cls, v: str) -> str:
        return v if v in INTENTS else "unknown"

    @field_validator("impact")
    @classmethod
    def _known_impact(cls, v: str) -> str:
        return v if v in IMPACTS else "sensitive"
