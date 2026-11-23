from sqlalchemy import Column, Integer, String, DateTime, ForeignKey, Text, Boolean, Index, UniqueConstraint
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
    role = Column(String, default="user")  # user | support | admin | superadmin (enforced by app/api/portal_deps.py)
    status = Column(String, default="active")  # active | suspended (a suspended account cannot sign in or call the API)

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
    command_id = Column(Integer, nullable=True)  # the task it is about (Retry / Details)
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
    # --- context-aware routing (see services/permission_routing.py) ---
    # `status` stays the one authoritative state: pending | allowed_once | allowed_session | always_allowed
    # (= approved) | denied (= rejected) | expired | cancelled | invalidated. `resolved_at` is the response time.
    task_id = Column(Integer, nullable=True, index=True)           # the task (command) the approval is for
    conversation_id = Column(Integer, nullable=True, index=True)
    initiating_device_id = Column(Integer, nullable=True)          # device the user started the task from
    initiating_platform = Column(String, nullable=True)            # desktop | mobile
    initiating_surface = Column(String, nullable=True)             # chat | browser_automation | form_automation | file_manager | terminal | applications | other_tool
    initiating_route = Column(String, nullable=True)               # screen identifier inside that app
    execution_device_id = Column(Integer, nullable=True)           # the PC that will run the action
    execution_requirement = Column(String, nullable=True)          # app_approval | explicit_confirmation | os_elevation | local_confirmation
    preferred_ui_route = Column(String, nullable=True)             # where the request should be shown
    fallback_ui_route = Column(String, nullable=True)
    requested_action = Column(String, nullable=True)               # e.g. file.delete, terminal.execute
    request_summary = Column(Text, nullable=True)                  # plain-language description (no secrets, no form values)
    request_details = Column(Text, nullable=True)                  # JSON: affected files / app / destination
    responded_by_device_id = Column(Integer, nullable=True)
    approved_action_hash = Column(String(64), nullable=True)       # fingerprint of the exact action that was approved
    task_version = Column(Integer, default=1)                      # bumped when the task's material details change
    routing_status = Column(String, default="unrouted")            # unrouted | delivered | displayed | pending_center | rerouted

    __table_args__ = (
        Index("ix_permreq_user_status", "user_id", "status"),
        Index("ix_permreq_device_status", "initiating_device_id", "status"),
        Index("ix_permreq_task_status", "task_id", "status"),
    )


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
    short_hash = Column(String, nullable=True)         # the short code typed by hand (manual connection)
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


class FormSession(Base):
    """One run of "fill this web form": the state machine position, the exact draft version, and what was submitted."""
    __tablename__ = "form_sessions"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    conversation_id = Column(Integer, nullable=True, index=True)
    device_id = Column(Integer, nullable=True)
    task_id = Column(Integer, nullable=True)            # the command that started it
    browser_install_id = Column(String(64), nullable=True)  # which browser profile (no cookies or tokens)
    form_url = Column(Text)
    final_url = Column(Text, nullable=True)
    form_title = Column(String, nullable=True)
    domain = Column(String, nullable=True)
    workflow_status = Column(String, default="CREATED", index=True)
    status_reason = Column(Text, nullable=True)
    schema_version = Column(Integer, default=0)
    draft_version = Column(Integer, default=1)
    approved_draft_hash = Column(String(64), nullable=True)
    approval_timestamp = Column(DateTime, nullable=True)
    submitted_timestamp = Column(DateTime, nullable=True)
    confirmation_reference = Column(String, nullable=True)
    instructions = Column(Text, nullable=True)
    risk_json = Column(Text, nullable=True)            # warnings about the form (passwords, payment, declarations...)
    page_json = Column(Text, nullable=True)            # navigation info: has_next, captcha, login
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow, onupdate=datetime.utcnow)


class FormField(Base):
    __tablename__ = "form_fields"
    id = Column(Integer, primary_key=True, index=True)
    session_id = Column(Integer, ForeignKey("form_sessions.id"), index=True)
    stable_key = Column(String)
    label = Column(Text)
    field_type = Column(String)
    required = Column(Boolean, default=False)
    proposed_value_json = Column(Text, nullable=True)
    actual_value_json = Column(Text, nullable=True)     # what the browser form showed after filling
    value_source = Column(String, nullable=True)        # user_message | user_edit | existing_form | none
    confidence = Column(String, nullable=True)          # exact | semantic | none (a guide for review, never proof)
    validation_status = Column(String, default="unknown")  # valid | invalid | unknown | manual
    user_reviewed = Column(Boolean, default=False)
    changed_since_approval = Column(Boolean, default=False)
    field_metadata_json = Column(Text, nullable=True)   # options, accept, max_length, pattern, section, error
    position = Column(Integer, default=0)


class FormAttachment(Base):
    __tablename__ = "form_attachments"
    id = Column(Integer, primary_key=True, index=True)
    session_id = Column(Integer, ForeignKey("form_sessions.id"), index=True)
    field_key = Column(String)
    source = Column(String)                    # pc | chat
    pc_path = Column(Text, nullable=True)      # a path on the user's PC; only the agent ever opens it
    attachment_id = Column(String(64), nullable=True)  # a chat file (existing attachments table)
    original_filename = Column(String)
    file_size = Column(Integer, nullable=True)
    detected_mime_type = Column(String, nullable=True)
    upload_status = Column(String, default="pending")  # pending | checked | attached | failed
    error = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class FormApproval(Base):
    """A one-time, versioned approval of the exact reviewed draft."""
    __tablename__ = "form_approvals"
    id = Column(Integer, primary_key=True, index=True)
    session_id = Column(Integer, ForeignKey("form_sessions.id"), index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    draft_version = Column(Integer)
    approved_draft_hash = Column(String(64))
    approval_status = Column(String, default="active")  # active | used | invalidated | expired
    final_confirmation = Column(Boolean, default=False)
    approved_at = Column(DateTime, default=datetime.utcnow)
    expires_at = Column(DateTime, nullable=True)
    invalidated_at = Column(DateTime, nullable=True)
    invalidated_reason = Column(String, nullable=True)


class PermissionDecision(Base):
    """The user's one final decision on a permission request. The unique key on permission_request_id is what
    guarantees a request can never get two conflicting decisions, whatever the clients do at the same time."""
    __tablename__ = "permission_decisions"
    id = Column(Integer, primary_key=True, index=True)
    permission_request_id = Column(Integer, ForeignKey("permission_requests.id"), nullable=False)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    device_id = Column(Integer, nullable=True)                     # the device that answered
    decision = Column(String)                                      # allow_once | allow_session | always_allow | deny
    approved_action_hash = Column(String(64), nullable=True)
    task_version = Column(Integer, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)

    __table_args__ = (UniqueConstraint("permission_request_id", name="uq_permission_decisions_request"),)


class PermissionAuditEvent(Base):
    """Every significant step of a permission request: created, routed, delivered, displayed, answered, expired,
    cancelled, invalidated, delivery failed. Never holds form values, credentials or file contents."""
    __tablename__ = "permission_audit_events"
    id = Column(Integer, primary_key=True, index=True)
    permission_request_id = Column(Integer, ForeignKey("permission_requests.id"), index=True)
    user_id = Column(Integer, nullable=True)
    task_id = Column(Integer, nullable=True)
    event_type = Column(String)
    from_status = Column(String, nullable=True)
    to_status = Column(String, nullable=True)
    device_id = Column(Integer, nullable=True)
    detail = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


# ------------------------------------------------------------------ command understanding (app/understanding)

class CapabilityDocument(Base):
    """A snapshot of one Tool Registry entry as the understanding layer documents it (see app/understanding/capabilities.py).
    The registry stays the source of truth: rows are refreshed from it, and a capability that left the registry is
    marked inactive instead of being trusted."""
    __tablename__ = "capability_documents"
    id = Column(Integer, primary_key=True, index=True)
    capability_id = Column(String, unique=True, index=True)
    title = Column(String)
    content = Column(Text)            # the searchable text
    meta = Column(Text, nullable=True)  # JSON: the full capability record
    version = Column(String(16))
    is_active = Column(Boolean, default=True)
    updated_at = Column(DateTime, default=datetime.utcnow)


class CommandExample(Base):
    """A phrase -> understood intent pair learned from a real outcome. Sanitised (no paths, addresses, numbers) and never
    used for retrieval until a person verifies it (is_verified)."""
    __tablename__ = "command_examples"
    id = Column(Integer, primary_key=True, index=True)
    example_text = Column(Text)
    intent = Column(String, index=True)
    normalized_intent = Column(String, nullable=True)
    expected_outcome = Column(String)  # an Outcome value, or a result category such as completed / failed
    meta = Column(Text, nullable=True)
    is_verified = Column(Boolean, default=False)
    created_at = Column(DateTime, default=datetime.utcnow)


class CommandInterpretation(Base):
    """What the understanding layer made of one message, for audit and offline evaluation. Owned by one user."""
    __tablename__ = "command_interpretations"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    conversation_id = Column(Integer, nullable=True, index=True)
    message_id = Column(Integer, nullable=True)
    command_id = Column(Integer, nullable=True, index=True)   # the task the message became, if any
    original_message = Column(Text)
    normalized_message = Column(Text)
    intent = Column(String, index=True)
    structured_result = Column(Text)  # JSON of the validated StructuredIntent
    feasibility = Column(String)
    retrieval_metadata = Column(Text, nullable=True)
    outcome = Column(String, nullable=True)  # what finally happened: completed, failed, rejected, corrected, ...
    latency_ms = Column(Integer, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow, index=True)


class ClarificationState(Base):
    """A question NeuroDesk asked because a request was ambiguous or incomplete, and what it needs to carry on."""
    __tablename__ = "clarification_states"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    conversation_id = Column(Integer, nullable=True, index=True)
    task_id = Column(Integer, nullable=True)
    pending_question = Column(Text)
    missing_fields = Column(Text, nullable=True)   # JSON list
    partial_intent = Column(Text, nullable=True)   # JSON: how the answer completes the request
    status = Column(String, default="pending")     # pending | resolved | cancelled | expired | superseded
    expires_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class FormProfileItem(Base):
    """A detail the user chose to save for future forms (name, phone, school...). Used only with their consent: items
    marked sensitive (ID numbers, bank details) are never filled without asking, and nothing is ever invented."""
    __tablename__ = "form_profile_items"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    item_key = Column(String)                 # normalized label
    label = Column(String)
    value = Column(Text)
    source = Column(String, default="user")   # user | form:<domain>
    sensitive = Column(Boolean, default=False)
    allow_auto_use = Column(Boolean, default=True)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow, onupdate=datetime.utcnow)


class FormTemplate(Base):
    """What a recurring form needs: which of its labels the saved details answer, and which documents it asks for.
    Never the answers themselves: every use re-reads the current form and still needs a fresh approval."""
    __tablename__ = "form_templates"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    name = Column(String)
    domain = Column(String, index=True)
    mappings_json = Column(Text, default="[]")   # [{"label", "vault_key"}] and [{"label", "doc_type"}] for upload fields
    created_at = Column(DateTime, default=datetime.utcnow)


class LLMUsage(Base):
    """One model call: its tokens and estimated cost, so a conversation's AI cost can be added up. No prompt text is stored."""
    __tablename__ = "llm_usage"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, nullable=True, index=True)
    conversation_id = Column(Integer, nullable=True, index=True)
    model = Column(String(80))
    purpose = Column(String(40))  # plan | agent | json
    prompt_tokens = Column(Integer, default=0)
    cached_tokens = Column(Integer, default=0)
    completion_tokens = Column(Integer, default=0)
    reasoning_tokens = Column(Integer, default=0)
    cost_usd = Column(String(32), default="0")  # decimal text, summed in Python (SQLite has no exact decimals)
    created_at = Column(DateTime, default=datetime.utcnow)


from app.database import portal_models  # noqa: E402,F401  (registers the web-portal tables on Base)


class EmailDigestSchedule(Base):
    """A recurring (or one-time) AI summary of the user's email, delivered as a real message into a chat.
    Relative periods ("yesterday") are stored as a strategy and resolved when the schedule runs, never at creation."""
    __tablename__ = "email_digest_schedules"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True, nullable=False)
    name = Column(String(80), nullable=False)
    account_ids = Column(Text, default="[]")            # JSON list of email_accounts.id (all must belong to the user)
    summary_type = Column(String, default="all")        # all | unread | important | needs_response
    filters_json = Column(Text, default="{}")           # {"sender": "", "subject": "", "keyword": ""}
    date_strategy = Column(String, default="yesterday")
    custom_start = Column(String, nullable=True)        # YYYY-MM-DD, only for the "custom" strategy
    custom_end = Column(String, nullable=True)          # inclusive
    frequency = Column(String, default="daily")         # once | daily | weekdays | weekly | monthly | custom
    run_time = Column(String, default="08:00")          # HH:MM in the schedule's own timezone
    run_date = Column(String, nullable=True)            # YYYY-MM-DD, once
    weekdays_json = Column(Text, default="[]")          # Monday = 0 (weekly / custom)
    day_of_month = Column(Integer, default=1)           # monthly
    tz_name = Column(String, nullable=True)             # IANA name, preferred when valid
    tz_offset_minutes = Column(Integer, default=0)      # fixed offset used when tz_name is empty
    destination_conversation_id = Column(Integer, ForeignKey("conversations.id"), nullable=True)
    destination_mode = Column(String, default="default")  # existing | dedicated | default
    summary_format = Column(String, default="detailed")   # detailed | brief
    notify = Column(Integer, default=1)
    is_enabled = Column(Integer, default=1)
    next_run_at = Column(DateTime, nullable=True, index=True)  # UTC
    last_run_at = Column(DateTime, nullable=True)
    last_status = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)


class EmailDigestExecution(Base):
    """One run of the email summary pipeline (typed in chat, from the Mail screen, or by a schedule). The source of
    truth for progress and result: the apps restore it from here after a reconnect. Holds no email bodies."""
    __tablename__ = "email_digest_executions"
    id = Column(Integer, primary_key=True, index=True)
    schedule_id = Column(Integer, ForeignKey("email_digest_schedules.id", ondelete="SET NULL"), nullable=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True, nullable=False)
    execution_key = Column(String(160), unique=True, nullable=False)  # idempotency: one row per schedule slot / request
    trigger = Column(String, default="chat")            # chat | mail | schedule | run_now
    status = Column(String, default="queued")           # queued | running | completed | partial | failed | missed
    stage = Column(String, nullable=True)
    request_json = Column(Text, default="{}")           # account ids, strategy, filters (no email content)
    conversation_id = Column(Integer, nullable=True)
    requested_period_start = Column(DateTime, nullable=True)  # UTC, inclusive
    requested_period_end = Column(DateTime, nullable=True)    # UTC, exclusive
    total_emails = Column(Integer, default=0)
    total_threads = Column(Integer, default=0)
    processed_emails = Column(Integer, default=0)
    summary_message_id = Column(Integer, nullable=True)
    result_json = Column(Text, nullable=True)           # structured summary (no raw bodies)
    error_code = Column(String, nullable=True)
    error_message = Column(Text, nullable=True)
    started_at = Column(DateTime, default=datetime.utcnow)
    completed_at = Column(DateTime, nullable=True)


class EmailDraft(Base):
    """One email being composed: the single workflow for new mail, replies and forwards (chat, REST and the apps all edit this row).
    from_address is always the connected account's own address, set by the server, never typed by the client."""
    __tablename__ = "email_drafts"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True, nullable=False)
    email_account_id = Column(Integer, ForeignKey("email_accounts.id"), index=True, nullable=False)
    conversation_id = Column(Integer, nullable=True, index=True)
    kind = Column(String, default="new")                 # new | reply | forward
    from_address = Column(String, nullable=False)
    to_json = Column(Text, default="[]")
    cc_json = Column(Text, default="[]")
    bcc_json = Column(Text, default="[]")
    subject = Column(String, default="")
    body = Column(Text, default="")
    attachment_ids_json = Column(Text, default="[]")     # ids of chat attachments (attachments.id) owned by the user
    source_message_id = Column(String, nullable=True)    # provider message being replied to / forwarded
    thread_id = Column(String, nullable=True)
    version = Column(Integer, default=1)                 # every edit bumps it; a send names the version it shows
    draft_status = Column(String, default="draft")       # draft | sending | sent | failed | unknown | cancelled
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)


class EmailSendRecord(Base):
    """The outcome of one send attempt. idempotency_key (draft id + version) is unique: the same draft version can never be sent twice,
    and an uncertain result is recorded as "unknown" and is not retried automatically."""
    __tablename__ = "email_send_records"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True, nullable=False)
    email_account_id = Column(Integer, ForeignKey("email_accounts.id"), index=True, nullable=False)
    draft_id = Column(Integer, nullable=True, index=True)
    provider_message_id = Column(String, nullable=True)
    provider_thread_id = Column(String, nullable=True)
    idempotency_key = Column(String(160), unique=True, nullable=False)
    recipients_json = Column(Text, default="[]")
    subject = Column(String, default="")
    send_status = Column(String, default="sending")      # sending | sent | unconfirmed | failed | unknown
    verified = Column(Integer, default=0)                # 1 when the provider's Sent folder shows the message
    sent_at = Column(DateTime, nullable=True)
    error_code = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)
