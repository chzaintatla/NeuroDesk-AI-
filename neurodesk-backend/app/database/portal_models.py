"""Web portal tables: subscription plans, subscriptions, manual (bank transfer) payment requests with a receipt picture,
support tickets, documentation, announcements and the admin audit trail. Users and devices stay in models.py."""

from datetime import datetime

from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Integer, String, Text

from app.database.db import Base


class SubscriptionPlan(Base):
    __tablename__ = "subscription_plans"
    id = Column(Integer, primary_key=True, index=True)
    slug = Column(String, unique=True, index=True)
    name = Column(String)
    description = Column(Text, default="")
    price_monthly_cents = Column(Integer, default=0)
    price_yearly_cents = Column(Integer, nullable=True)  # none: yearly billing is not offered
    currency = Column(String, default="USD")
    trial_days = Column(Integer, default=0)
    features_json = Column(Text, default="[]")  # list of strings shown on the pricing page
    max_devices = Column(Integer, default=1)
    ai_requests_per_month = Column(Integer, nullable=True)  # none: unlimited
    automation_tasks_per_month = Column(Integer, nullable=True)
    storage_mb = Column(Integer, nullable=True)
    browser_automation = Column(Boolean, default=True)
    support_level = Column(String, default="standard")  # standard | priority
    is_featured = Column(Boolean, default=False)
    is_active = Column(Boolean, default=True)
    is_archived = Column(Boolean, default=False)
    sort_order = Column(Integer, default=0)
    version = Column(Integer, default=1)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)


class Subscription(Base):
    __tablename__ = "subscriptions"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    plan_id = Column(Integer, ForeignKey("subscription_plans.id"))
    status = Column(
        String, default="pending", index=True
    )  # pending|trialing|active|past_due|cancelled|expired|suspended
    billing_cycle = Column(String, default="monthly")  # monthly | yearly
    started_at = Column(DateTime, nullable=True)
    current_period_start = Column(DateTime, nullable=True)
    current_period_end = Column(DateTime, nullable=True)
    cancel_at_period_end = Column(Boolean, default=False)
    cancelled_at = Column(DateTime, nullable=True)
    is_complimentary = Column(Boolean, default=False)
    plan_snapshot_json = Column(
        Text, default="{}"
    )  # the plan's terms when this subscription was created: later plan edits do not change it
    created_at = Column(DateTime, default=datetime.utcnow)


class SubscriptionEvent(Base):
    __tablename__ = "subscription_events"
    id = Column(Integer, primary_key=True, index=True)
    subscription_id = Column(Integer, ForeignKey("subscriptions.id"), index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    event = Column(String)
    detail = Column(Text, default="")
    actor_id = Column(Integer, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class PaymentRequest(Base):
    """A bank-transfer payment the user reports with a receipt picture. It pays nothing by itself: an admin compares the
    receipt with the bank account and approves it, and only then is the subscription activated."""

    __tablename__ = "payment_requests"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    plan_id = Column(Integer, ForeignKey("subscription_plans.id"))
    billing_cycle = Column(String, default="monthly")
    amount_cents = Column(Integer)
    currency = Column(String, default="USD")
    method = Column(String, default="bank_transfer")
    transaction_ref = Column(String, default="")  # the transaction id / reference printed on the receipt
    payer_name = Column(String, default="")
    receipt_file = Column(String)  # file name under MEDIA_DIR/portal/receipts, served only to the owner and staff
    receipt_sha256 = Column(String, index=True)  # the same picture cannot be submitted twice
    status = Column(String, default="pending", index=True)  # pending | approved | rejected
    plan_snapshot_json = Column(Text, default="{}")
    subscription_id = Column(Integer, nullable=True)
    invoice_number = Column(String, nullable=True, unique=True)
    reviewed_by = Column(Integer, nullable=True)
    reviewed_at = Column(DateTime, nullable=True)
    reject_reason = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class SupportTicket(Base):
    __tablename__ = "support_tickets"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    subject = Column(String)
    category = Column(String, default="other")
    priority = Column(String, default="normal")  # low | normal | high | urgent
    status = Column(String, default="open", index=True)  # open|in_progress|waiting_user|waiting_support|resolved|closed
    assigned_to = Column(Integer, nullable=True, index=True)
    rating = Column(Integer, nullable=True)
    rating_comment = Column(Text, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)


class TicketMessage(Base):
    __tablename__ = "ticket_messages"
    id = Column(Integer, primary_key=True, index=True)
    ticket_id = Column(Integer, ForeignKey("support_tickets.id"), index=True)
    author_id = Column(Integer, ForeignKey("users.id"))
    author_role = Column(String, default="user")  # user | staff
    body = Column(Text, default="")
    is_internal = Column(Boolean, default=False)  # staff-only note: never returned to the customer
    attachment_file = Column(String, nullable=True)
    attachment_name = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)


class DocCategory(Base):
    __tablename__ = "doc_categories"
    id = Column(Integer, primary_key=True, index=True)
    slug = Column(String, unique=True, index=True)
    name = Column(String)
    sort_order = Column(Integer, default=0)


class DocArticle(Base):
    __tablename__ = "doc_articles"
    id = Column(Integer, primary_key=True, index=True)
    category_id = Column(Integer, ForeignKey("doc_categories.id"), index=True)
    slug = Column(String, unique=True, index=True)
    title = Column(String)
    summary = Column(String, default="")
    body_md = Column(Text, default="")
    tags = Column(String, default="")
    status = Column(String, default="draft", index=True)  # draft | published | archived
    sort_order = Column(Integer, default=0)
    helpful_yes = Column(Integer, default=0)
    helpful_no = Column(Integer, default=0)
    created_at = Column(DateTime, default=datetime.utcnow)
    updated_at = Column(DateTime, default=datetime.utcnow)


class Faq(Base):
    __tablename__ = "faqs"
    id = Column(Integer, primary_key=True, index=True)
    question = Column(String)
    answer = Column(Text)
    sort_order = Column(Integer, default=0)
    is_published = Column(Boolean, default=True)


class Announcement(Base):
    __tablename__ = "announcements"
    id = Column(Integer, primary_key=True, index=True)
    title = Column(String)
    body = Column(Text, default="")
    kind = Column(String, default="news")  # maintenance | feature | release | downtime | security | billing | news
    audience = Column(String, default="all")  # all | subscribers
    priority = Column(String, default="normal")  # normal | high
    starts_at = Column(DateTime, nullable=True)
    ends_at = Column(DateTime, nullable=True)
    is_published = Column(Boolean, default=False)
    created_at = Column(DateTime, default=datetime.utcnow)


class PortalAuditLog(Base):
    """Who did which sensitive admin action to what. Rows are only ever added."""

    __tablename__ = "portal_audit_logs"
    id = Column(Integer, primary_key=True, index=True)
    actor_id = Column(Integer, index=True)
    actor_email = Column(String)
    action = Column(String, index=True)
    target_type = Column(String, default="")
    target_id = Column(String, default="")
    detail = Column(Text, default="")
    created_at = Column(DateTime, default=datetime.utcnow, index=True)


class PortalSetting(Base):
    __tablename__ = "portal_settings"
    key = Column(String, primary_key=True)
    value = Column(Text, default="")


class UserFeedback(Base):
    """Bug reports, feedback with a star rating and support messages sent from the mobile or desktop app (/support/messages)."""

    __tablename__ = "user_feedback"
    id = Column(Integer, primary_key=True, index=True)
    ref = Column(String, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), index=True)
    email = Column(String)
    kind = Column(String, index=True)  # bug | feedback | support | delete_account
    message = Column(Text, default="")
    rating = Column(Integer, nullable=True)
    screenshot = Column(String, nullable=True)
    diagnostics = Column(Text, default="")
    created_at = Column(DateTime, default=datetime.utcnow, index=True)


class AppDownload(Base):
    """A verified installer or store link that an administrator publishes on the Downloads page. Nothing is shown until added."""

    __tablename__ = "app_downloads"
    id = Column(Integer, primary_key=True, index=True)
    platform = Column(String, index=True)  # windows | android | ios | agent | extension | other
    title = Column(String)
    version = Column(String, default="")
    url = Column(String)  # https only
    sha256 = Column(String, default="")  # optional checksum of the file, shown so users can verify it
    size_mb = Column(Integer, nullable=True)
    requirements = Column(Text, default="")
    release_notes = Column(Text, default="")
    released_at = Column(DateTime, nullable=True)
    is_published = Column(Boolean, default=False)
    sort_order = Column(Integer, default=0)
    created_at = Column(DateTime, default=datetime.utcnow)
