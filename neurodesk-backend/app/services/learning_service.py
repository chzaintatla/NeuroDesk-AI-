"""Per-user learning: turn each user's own command history into planner context.

The LLM's weights are never trained here. Instead, every completed command is
kept as a worked example (command -> plan -> outcome), and the next time the
user asks for something similar, their own successful plans are shown to the
model as examples and their failures as things to avoid. Habits are counted
automatically so frequently-used commands carry more weight.
"""

import json
import re
from datetime import datetime
from typing import List

from sqlalchemy.orm import Session

from app.database.models import Command, CommandHistory, Habit, UserMemory

SUCCESS_STATUSES = ("completed", "done", "success")
FAILURE_STATUSES = ("failed", "error")

_HISTORY_SCAN_LIMIT = 200  # recent commands considered when looking for similar ones
_MAX_EXAMPLES = 3
_MAX_FAILURES = 2
_MIN_SIMILARITY = 0.3

_STOPWORDS = {
    "a",
    "an",
    "the",
    "my",
    "me",
    "to",
    "and",
    "of",
    "in",
    "on",
    "for",
    "it",
    "please",
    "can",
    "you",
    "i",
    "is",
    "this",
    "that",
    "with",
    "from",
    "at",
}


def _normalize(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "").strip().lower())


def _tokens(text: str) -> set:
    return {t for t in re.findall(r"[a-z0-9_.\-]+", _normalize(text)) if t not in _STOPWORDS}


def _similarity(a: set, b: set) -> float:
    if not a or not b:
        return 0.0
    return len(a & b) / len(a | b)


def _compact_plan(plan_json: str) -> str:
    """Keep only the fields the planner needs to reuse a past plan."""
    try:
        plan = json.loads(plan_json or "{}")
    except ValueError:
        return ""
    steps = plan.get("step_details") or [plan]
    # Plain text rather than JSON, so Windows paths aren't shown with escaped
    # backslashes that the model would then copy into its own plan.
    keep = ("tool", "action", "target", "agent_type", "powershell_command")
    parts = []
    for i, s in enumerate(steps, 1):
        if isinstance(s, dict):
            fields = [f"{k}={s[k]}" for k in keep if s.get(k)]
            if fields:
                parts.append(f"step {i}: " + ", ".join(fields))
    return " | ".join(parts)[:800]


def record_outcome(db: Session, command: Command, status: str) -> None:
    """Call when a command reaches a final status. Successful commands count
    toward the user's habits; the command row itself (with its plan and status)
    is what later becomes an example."""
    if (status or "").lower() not in SUCCESS_STATUSES or not command.command:
        return
    from app.services import selection_service  # imported here: selection_service imports this package's models first

    if selection_service.get_pref(db, command.user_id, "learn_habits") == "off":
        return  # the user turned off "Allow AI to learn my habits"
    habit_text = _normalize(command.command)[:255]
    habit = db.query(Habit).filter(Habit.user_id == command.user_id, Habit.habit == habit_text).first()
    if habit:
        habit.frequency += 1
        habit.last_used = datetime.utcnow()
    else:
        db.add(Habit(user_id=command.user_id, habit=habit_text, frequency=1, last_used=datetime.utcnow()))
    db.commit()


def build_learning_context(db: Session, user_id: int, command_text: str) -> str:
    """Context lines drawn from what this user has done before."""
    lines: List[str] = []

    facts = db.query(UserMemory).filter(UserMemory.user_id == user_id).order_by(UserMemory.id.desc()).limit(5).all()
    if facts:
        lines.append("Facts the user saved:")
        lines.extend(f"- {f.key + ': ' if f.key else ''}{f.value}" for f in reversed(facts) if f.value)

    habits = db.query(Habit).filter(Habit.user_id == user_id).order_by(Habit.frequency.desc()).limit(5).all()
    if habits:
        lines.append("This user's most frequent commands:")
        lines.extend(f"- {h.habit} (x{h.frequency})" for h in habits)

    query = _tokens(command_text)
    history = (
        db.query(Command)
        .filter(Command.user_id == user_id, Command.execution_plan.isnot(None))
        .order_by(Command.created_at.desc())
        .limit(_HISTORY_SCAN_LIMIT)
        .all()
    )
    scored = sorted(
        ((_similarity(query, _tokens(c.command)), c) for c in history),
        key=lambda pair: pair[0],
        reverse=True,
    )

    examples, failures, seen = [], [], set()
    for score, cmd in scored:
        if score < _MIN_SIMILARITY:
            break
        key = _normalize(cmd.command)
        if key in seen:
            continue
        status = (cmd.status or "").lower()
        if status in SUCCESS_STATUSES and len(examples) < _MAX_EXAMPLES:
            plan = _compact_plan(cmd.execution_plan)
            if plan:
                examples.append(f'- "{cmd.command}" -> {plan}')
                seen.add(key)
        elif status in FAILURE_STATUSES and len(failures) < _MAX_FAILURES:
            result = (
                db.query(CommandHistory)
                .filter(CommandHistory.command_id == cmd.id)
                .order_by(CommandHistory.id.desc())
                .first()
            )
            error = (result.result or "")[:200] if result else ""
            plan = _compact_plan(cmd.execution_plan)
            failures.append(f'- "{cmd.command}" -> {plan} failed{": " + error if error else ""}')
            seen.add(key)

    if examples:
        lines.append("Plans that WORKED for this user on similar commands (reuse their paths/apps when relevant):")
        lines.extend(examples)
    if failures:
        lines.append("Plans that FAILED for this user on similar commands (do not repeat the same approach):")
        lines.extend(failures)

    return "\n".join(lines)
