from sqlalchemy import Column, Integer, String, DateTime, ForeignKey, Text, Boolean
from sqlalchemy.orm import relationship
from datetime import datetime
from app.database.db import Base

class User(Base):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String)
    email = Column(String, unique=True, index=True)
    password = Column(String)
    is_verified = Column(Integer, default=0) # using Integer 0/1 for sqlite boolean
    otp_code = Column(String, nullable=True)  # HMAC hash of the code, never the code itself
    otp_expires_at = Column(DateTime, nullable=True)
    otp_sent_at = Column(DateTime, nullable=True)
    otp_attempts = Column(Integer, default=0)
    # password reset (separate from sign-up verification)
    reset_code = Column(String, nullable=True)
    reset_expires_at = Column(DateTime, nullable=True)
    reset_sent_at = Column(DateTime, nullable=True)
    reset_attempts = Column(Integer, default=0)
    created_at = Column(DateTime, nullable=True)  # accounts made before this column existed have no value
    avatar_url = Column(String, nullable=True)  # a reference to the picture file, never the image itself

    devices = relationship("Device", back_populates="owner")
    commands = relationship("Command", back_populates="owner")

class Device(Base):
    __tablename__ = "devices"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    device_name = Column(String)
    os = Column(String)
    status = Column(String)
    last_seen = Column(DateTime, default=datetime.utcnow)
    # Device credential from QR pairing: only its hash is stored. Revoking clears it and refuses the PC.
    token_hash = Column(String, nullable=True, index=True)
    token_issued_at = Column(DateTime, nullable=True)
    revoked_at = Column(DateTime, nullable=True)

    owner = relationship("User", back_populates="devices")

class Command(Base):
    __tablename__ = "commands"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    device_id = Column(Integer, ForeignKey("devices.id"))
    command = Column(Text)
    status = Column(String, default="pending")
    execution_plan = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)
    conversation_id = Column(Integer, nullable=True, index=True)  # the chat this task belongs to, if any

    owner = relationship("User", back_populates="commands")

class Conversation(Base):
    """One chat thread. Messages and tasks hang off it; the phone lists these like a chat app's history."""
    __tablename__ = "conversations"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    title = Column(String, default="New conversation")
    title_state = Column(String, default="auto")  # auto (first words) | ai (model-written) | user (renamed by hand)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)
    last_message_at = Column(DateTime, default=datetime.utcnow)
    is_archived = Column(Integer, default=0)
    is_deleted = Column(Integer, default=0)
    email_session_id = Column(Integer, nullable=True)  # the browser Gmail account chosen in this chat, reused until switched
    browser_install_id = Column(String(64), nullable=True)  # the browser profile this chat automates (its NeuroDesk extension)
    browser_device_id = Column(Integer, nullable=True)
    browser_label = Column(String, nullable=True)  # e.g. "Chrome · Work (me@company.com)"


class Message(Base):
    __tablename__ = "messages"
    id = Column(Integer, primary_key=True, index=True)
    conversation_id = Column(Integer, ForeignKey("conversations.id"), index=True)
    role = Column(String)  # user | assistant | system | tool
    content = Column(Text)
    message_type = Column(String, default="text")  # text | task | result | status | error
    command_id = Column(Integer, ForeignKey("commands.id"), nullable=True, index=True)
    meta = Column(Text, nullable=True)  # JSON
    client_message_id = Column(String(64), nullable=True, index=True)  # set by the app, so a resend is recognised
    created_at = Column(DateTime, default=datetime.utcnow)


class ExecutionEvent(Base):
    """What happened to one task, in order: created, approved, sent to the PC, running, finished."""
    __tablename__ = "execution_events"
    id = Column(Integer, primary_key=True, index=True)
    command_id = Column(Integer, ForeignKey("commands.id"), index=True)
    device_id = Column(Integer, nullable=True)
    event_type = Column(String)
    message = Column(Text)
    meta = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class DeviceState(Base):
    """The last known state of a PC (open apps, active window, folder) as JSON, so it survives a restart."""
    __tablename__ = "device_states"
    device_id = Column(Integer, primary_key=True)
    data = Column(Text, default="{}")
    updated_at = Column(DateTime, default=datetime.utcnow)


class CommandHistory(Base):
    __tablename__ = "command_history"
    id = Column(Integer, primary_key=True, index=True)
    command_id = Column(Integer, ForeignKey("commands.id"))
    result = Column(Text)
    completed_at = Column(DateTime, default=datetime.utcnow)

class ExecutionLogs(Base):
    __tablename__ = "execution_logs"
    id = Column(Integer, primary_key=True, index=True)
    command_id = Column(Integer, ForeignKey("commands.id"))
    log = Column(Text)
    timestamp = Column(DateTime, default=datetime.utcnow)

class UserMemory(Base):
    __tablename__ = "user_memory"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    key = Column(String)
    value = Column(Text)

class AutomationTask(Base):
    __tablename__ = "automation_tasks"
    id = Column(Integer, primary_key=True, index=True)
    command_id = Column(Integer, ForeignKey("commands.id"))
    task_type = Column(String)
    status = Column(String)

class TaskExecution(Base):
    __tablename__ = "task_executions"
    id = Column(Integer, primary_key=True, index=True)
    command_id = Column(Integer, ForeignKey("commands.id"))
    status = Column(String)
    result = Column(Text, nullable=True)
    started_at = Column(DateTime, default=datetime.utcnow)
    ended_at = Column(DateTime, nullable=True)

class Habit(Base):
    __tablename__ = "habits"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    habit = Column(String)
    frequency = Column(Integer, default=1)
    last_used = Column(DateTime, default=datetime.utcnow)

class Workflow(Base):
    __tablename__ = "workflows"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    device_id = Column(Integer, ForeignKey("devices.id"), nullable=True)
    name = Column(String)
    description = Column(Text)

class WorkflowStep(Base):
    __tablename__ = "workflow_steps"
    id = Column(Integer, primary_key=True, index=True)
    workflow_id = Column(Integer, ForeignKey("workflows.id"))
    step_order = Column(Integer)
    action = Column(String)

class AIMemory(Base):
    __tablename__ = "ai_memory"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    memory_content = Column(Text)

class Notification(Base):
    __tablename__ = "notifications"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    message = Column(Text)
    is_read = Column(Integer, default=0)
    title = Column(String)
    kind = Column(String)  # task | schedule | permission | system
    created_at = Column(DateTime, default=datetime.utcnow)

class DeviceLog(Base):
    __tablename__ = "device_logs"
    id = Column(Integer, primary_key=True, index=True)
    device_id = Column(Integer, ForeignKey("devices.id"))
    log_content = Column(Text)
    timestamp = Column(DateTime, default=datetime.utcnow)

class UserPreference(Base):
    __tablename__ = "user_preferences"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    pref_key = Column(String)
    pref_value = Column(String)

class BrowserSession(Base):
    __tablename__ = "browser_sessions"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    url = Column(String)

class InstalledSoftware(Base):
    __tablename__ = "installed_software"
    id = Column(Integer, primary_key=True, index=True)
    device_id = Column(Integer, ForeignKey("devices.id"))
    software_name = Column(String)

class EmailLog(Base):
    __tablename__ = "email_logs"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    subject = Column(String)

class Booking(Base):
    __tablename__ = "bookings"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    details = Column(Text)

class Purchase(Base):
    __tablename__ = "purchases"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    item_name = Column(String)


class Permission(Base):
    """A user's standing policy for one resource category: ask_every_time | always_allow | deny."""
    __tablename__ = "permissions"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    category = Column(String)  # files | applications | browser | email | terminal | system
    mode = Column(String, default="ask_every_time")
    updated_at = Column(DateTime, default=datetime.utcnow, onupdate=datetime.utcnow)
    expires_at = Column(DateTime, nullable=True)  # set for "allow for this session"; the policy lapses after it


class PermissionRequest(Base):
    """A pending ask-every-time prompt tied to a specific command awaiting the user's decision."""
    __tablename__ = "permission_requests"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    command_id = Column(Integer, ForeignKey("commands.id"))
    category = Column(String)
    risk_level = Column(String)  # safe | low | medium | high | critical
    reason = Column(Text, nullable=True)
    status = Column(String, default="pending")  # pending | allowed_once | always_allowed | denied
    created_at = Column(DateTime, default=datetime.utcnow)
    resolved_at = Column(DateTime, nullable=True)
    expires_at = Column(DateTime, nullable=True)  # an approval not given by then is no longer valid


class SystemInventory(Base):
    """One row per device: the latest system-discovery snapshot (OS, hardware,
    available terminals). Refreshed by the agent, not the LLM — per the plan,
    the assistant answers "what OS am I on" from this table on request rather
    than pushing the whole inventory to mobile unprompted."""
    __tablename__ = "system_inventory"
    id = Column(Integer, primary_key=True, index=True)
    device_id = Column(Integer, ForeignKey("devices.id"), unique=True)
    os_name = Column(String, nullable=True)
    os_version = Column(String, nullable=True)
    architecture = Column(String, nullable=True)
    hostname = Column(String, nullable=True)
    cpu_count = Column(Integer, nullable=True)
    memory_total_gb = Column(String, nullable=True)
    disk_total_gb = Column(String, nullable=True)
    terminals = Column(Text, nullable=True)  # JSON list, e.g. ["cmd","powershell","pwsh"]
    updated_at = Column(DateTime, default=datetime.utcnow, onupdate=datetime.utcnow)
    # the app list (rows in installed_applications) and the last look at running apps
    apps_status = Column(String, nullable=True)        # ready | refreshing | failed (none yet: no row / null)
    apps_refreshed_at = Column(DateTime, nullable=True)
    apps_error = Column(Text, nullable=True)
    apps_command_id = Column(Integer, nullable=True)   # the discovery in progress, so a second tap does not start another
    running_json = Column(Text, nullable=True)
    running_at = Column(DateTime, nullable=True)


class InstalledApplication(Base):
    """An app installed on a PC, as the agent found it (Start menu + uninstall registry). Only what is needed to show
    and open it: no environment, credentials or files."""
    __tablename__ = "installed_applications"
    id = Column(Integer, primary_key=True, index=True)
    device_id = Column(Integer, ForeignKey("devices.id"))
    name = Column(String)
    discovered_at = Column(DateTime, default=datetime.utcnow)
    app_id = Column(String(32), nullable=True, index=True)   # stable id from the agent (not a list position)
    publisher = Column(String, nullable=True)
    version = Column(String, nullable=True)
    install_date = Column(String, nullable=True)
    install_location = Column(Text, nullable=True)
    app_type = Column(String, nullable=True)        # desktop | packaged
    scope = Column(String, nullable=True)           # user | machine
    source = Column(String, nullable=True)          # start_menu | registry | start_menu+registry
    category = Column(String, nullable=True)
    launchable = Column(Boolean, default=False)
    details = Column(Text, nullable=True)           # JSON: capabilities, adapter, limitations, duplicate_name, launch kind
    last_launched_at = Column(DateTime, nullable=True)


class AuditLog(Base):
    """Immutable record of every permission decision and sensitive action taken."""
    __tablename__ = "audit_logs"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    device_id = Column(Integer, ForeignKey("devices.id"), nullable=True)
    command_id = Column(Integer, ForeignKey("commands.id"), nullable=True)
    category = Column(String, nullable=True)
    action = Column(String)  # e.g. "permission_check", "permission_granted", "permission_denied"
    detail = Column(Text, nullable=True)
    result = Column(String, nullable=True)  # allowed | denied | asked
    created_at = Column(DateTime, default=datetime.utcnow)


class Schedule(Base):
    """A task that runs by itself at a set time (once, every day, or on chosen weekdays)."""
    __tablename__ = "schedules"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    device_id = Column(Integer, ForeignKey("devices.id"))
    name = Column(String)
    command = Column(Text, default="")            # natural-language command (AI planner), or empty...
    action_id = Column(String, nullable=True)     # ...a fixed quick action from /actions/catalog
    params_json = Column(Text, default="{}")
    kind = Column(String)                         # once | daily | weekly
    run_time = Column(String)                     # "HH:MM", the user's local time
    run_date = Column(String, nullable=True)      # "YYYY-MM-DD" for once
    days = Column(String, default="")             # "0,2,4" (Monday = 0) for weekly
    tz_offset_minutes = Column(Integer, default=0)  # the user's local time minus UTC
    enabled = Column(Integer, default=1)
    next_run_at = Column(DateTime, nullable=True, index=True)  # UTC
    last_run_at = Column(DateTime, nullable=True)
    last_status = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class TaskStep(Base):
    """One step of a task. A request of several steps is one task (task_id = the command of its first step);
    each step is also its own Command, linked here by command_id."""
    __tablename__ = "task_steps"
    id = Column(Integer, primary_key=True, index=True)
    task_id = Column(Integer, ForeignKey("commands.id"), index=True)
    command_id = Column(Integer, ForeignKey("commands.id"), index=True, unique=True)
    step_number = Column(Integer, default=1)
    action = Column(String)              # what the user sees, e.g. "Open in VS Code"
    tool_name = Column(String, nullable=True)
    status = Column(String, default="pending")
    input_data = Column(Text, nullable=True)   # JSON: the tool's arguments
    output_data = Column(Text, nullable=True)  # JSON: the standard tool result
    started_at = Column(DateTime, nullable=True)
    completed_at = Column(DateTime, nullable=True)


class PairingRequest(Base):
    """A short-lived, one-time QR pairing: the desktop creates it, the phone claims it with the code from the QR
    and approves it, and the desktop then collects the device credential once."""
    __tablename__ = "pairing_requests"
    id = Column(String, primary_key=True)              # random, not guessable
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    device_id = Column(Integer, ForeignKey("devices.id"), index=True)
    code_hash = Column(String)
    status = Column(String, default="pending")         # pending | claimed | approved | delivered | rejected | expired
    attempts = Column(Integer, default=0)
    issued_token = Column(String, nullable=True)       # held only until the desktop collects it
    created_at = Column(DateTime, default=datetime.utcnow)
    expires_at = Column(DateTime)
    claimed_at = Column(DateTime, nullable=True)
    approved_at = Column(DateTime, nullable=True)


class EmailAccount(Base):
    """A Gmail account the user connected through Google's own sign-in (OAuth). NeuroDesk never sees the
    password; it keeps only the tokens Google gave it, encrypted."""
    __tablename__ = "email_accounts"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    provider = Column(String, default="gmail")
    email = Column(String)
    refresh_token_enc = Column(Text)
    access_token_enc = Column(Text, nullable=True)
    access_expires_at = Column(DateTime, nullable=True)
    scopes = Column(Text, nullable=True)
    connected_at = Column(DateTime, default=datetime.utcnow)


class EmailSendPolicy(Base):
    """How replies may be sent from one account. "confirm" (default): every reply is shown first and sent only
    when the user says so. "auto": replies to the listed recipients go out without asking, up to a daily limit,
    until the policy expires or is switched off."""
    __tablename__ = "email_send_policies"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    account_id = Column(Integer, ForeignKey("email_accounts.id"), nullable=True, index=True)  # a Google-connected account
    browser_session_id = Column(Integer, nullable=True, index=True)  # or a Gmail account open in a browser profile
    mode = Column(String, default="confirm")  # confirm | auto
    allowed_recipients = Column(Text, default="")  # comma-separated addresses or @domains
    max_per_day = Column(Integer, default=10)
    expires_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class BrowserEmailSession(Base):
    """A Gmail account open in a browser profile on one of the user's PCs, as reported by the NeuroDesk extension
    in that profile. The id is NeuroDesk's own, so a choice in the chat points at exactly this profile and account,
    never at an address the user typed. Holds no cookies or tokens: only what Gmail shows on the page."""
    __tablename__ = "browser_email_sessions"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    device_id = Column(Integer, ForeignKey("devices.id"), index=True)
    install_id = Column(String(64))  # the extension in that profile
    browser = Column(String)
    profile_label = Column(String)
    account_index = Column(Integer)  # Gmail's /mail/u/<n>/
    email = Column(String, nullable=True)
    verified = Column(Integer, default=0)  # 1 when Gmail itself showed this address on the page
    status = Column(String, default="available")  # available | unavailable
    last_error = Column(Text, nullable=True)
    last_seen_at = Column(DateTime, default=datetime.utcnow)


class Attachment(Base):
    """A file in a chat (sent from the PC, a ZIP of a folder, a screenshot). The bytes live in FILES_DIR on the
    server; this row says whose it is, which chat and task it belongs to, and its checksum, so it survives a server
    restart and only its owner can download it."""
    __tablename__ = "attachments"
    id = Column(String(64), primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    conversation_id = Column(Integer, nullable=True, index=True)
    command_id = Column(Integer, nullable=True, index=True)
    name = Column(String)
    size = Column(Integer)
    sha256 = Column(String(64))
    stored_name = Column(String)
    created_at = Column(DateTime, default=datetime.utcnow)
