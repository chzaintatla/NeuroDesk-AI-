"""First-run content for the web portal: three starter plans and the user guide. Runs only while the table is empty, so
nothing an admin edited is ever overwritten. Every price, limit and article can be changed from the admin portal.

The plan limits are starting values, not commercial decisions: change them in Admin > Plans."""

import json

from sqlalchemy.orm import Session

from app.database.portal_models import DocArticle, DocCategory, Faq, SubscriptionPlan

PLANS = [
    dict(
        slug="pro",
        name="Pro",
        description="Every feature, on up to 3 PCs.",
        price_monthly_cents=1000,
        price_yearly_cents=None,
        max_devices=3,
        ai_requests_per_month=1500,
        automation_tasks_per_month=500,
        storage_mb=2000,
        browser_automation=True,
        support_level="standard",
        sort_order=1,
        is_featured=True,
        trial_days=0,
        features=[
            "Remote desktop: see and control your PC",
            "AI chat and commands",
            "Browser and e-mail automation",
            "Terminal commands with approval",
            "File manager and app control",
            "Task history and notifications",
            "Up to 3 connected PCs",
            "Standard support",
        ],
    ),
    dict(
        slug="plus",
        name="Plus",
        description="More PCs and higher limits.",
        price_monthly_cents=1500,
        price_yearly_cents=None,
        max_devices=5,
        ai_requests_per_month=3000,
        automation_tasks_per_month=1000,
        storage_mb=5000,
        browser_automation=True,
        support_level="standard",
        sort_order=2,
        trial_days=0,
        features=[
            "Everything in Pro",
            "Up to 5 connected PCs",
            "Higher AI and automation limits",
            "Form automation",
            "Standard support",
        ],
    ),
    dict(
        slug="business",
        name="Business",
        description="For heavy use and many machines.",
        price_monthly_cents=2000,
        price_yearly_cents=None,
        max_devices=10,
        ai_requests_per_month=None,
        automation_tasks_per_month=None,
        storage_mb=10000,
        browser_automation=True,
        support_level="priority",
        sort_order=3,
        trial_days=0,
        features=["Everything in Plus", "Up to 10 connected PCs", "No monthly AI or task cap", "Priority support"],
    ),
]

CATEGORIES = [
    ("getting-started", "Getting Started"),
    ("installation", "Installation Guide"),
    ("apps", "Mobile and Desktop Apps"),
    ("commands", "Command Reference"),
    ("security", "Security and Privacy"),
    ("troubleshooting", "Troubleshooting"),
    ("billing", "Subscription and Payment"),
]

# (category, slug, title, summary, markdown)
ARTICLES = [
    (
        "getting-started",
        "what-is-neurodesk",
        "What is NeuroDesk Ai?",
        "An assistant that controls your Windows PC from your phone.",
        """NeuroDesk Ai lets you control your Windows PC by writing (or saying) what you want in plain language, from the mobile app.

## What it can do
- Open, close and arrange apps and windows
- Browse, copy, move, rename, zip and send files
- Search the web and drive your browser
- Run terminal commands (always with your approval)
- Read and summarise e-mail, and help fill in forms
- Show your PC screen and let you control the mouse and keyboard (Remote Desktop)

## How it works
1. You send a message from the **mobile app**.
2. The **NeuroDesk server** understands it and prepares a plan.
3. The **Windows agent** on your PC carries the plan out, asking your permission for anything sensitive.
4. The result comes back to your phone.

The website never controls your PC. It manages your account, subscription, devices and support.""",
    ),
    (
        "getting-started",
        "system-requirements",
        "System requirements",
        "What you need before you start.",
        """- A Windows PC (Windows 10 or 11) that stays switched on and online when you want to use it
- An Android or iOS phone with the NeuroDesk app
- A NeuroDesk account (free to create)
- An internet connection on both devices

Some features need extra setup: e-mail needs a connected mail account, browser automation needs the NeuroDesk browser extension.""",
    ),
    (
        "getting-started",
        "create-account",
        "Creating an account and signing in",
        "Register, verify your e-mail, sign in.",
        """1. Open the app or this website and choose **Register**.
2. Enter your name, e-mail and a strong password.
3. We send a verification code to your e-mail. Enter it to finish.
4. Sign in with the same e-mail and password.

Forgot your password? Choose **Forgot password**, enter your e-mail and follow the code we send.""",
    ),
    (
        "installation",
        "install-agent",
        "Installing the Windows agent",
        "Install the agent on your PC and connect it.",
        """1. Download the installer from your account's **Devices** page (or the link your administrator gave you).
2. Run the installer and follow the steps. Windows may ask for permission to install.
3. Start **NeuroDesk** on your PC. It shows a **QR code**.
4. In the mobile app open **Connect a PC** and scan the QR code.
5. The PC appears under **Devices** as *Online*.

## Check the connection
Open the mobile app. Your PC should show as online. Send a simple message such as "open notepad" to confirm.

If it does not connect, see the Troubleshooting guide.""",
    ),
    (
        "apps",
        "using-the-app",
        "Using chat, tools and history",
        "The main screens of the mobile app.",
        """- **Chat** – type or speak what you want done. Use the conversation list to return to earlier chats.
- **Tools** – shortcuts for common actions such as files, apps and system information.
- **History** – every task that was run, with its result.
- **Notifications** – task results, permission questions and account news.
- **Settings** – language, theme, permissions and your PC connection.

When NeuroDesk needs your permission (for example to delete a file), it asks you first on the phone.""",
    ),
    (
        "apps",
        "remote-desktop",
        "Remote desktop: view and control your PC",
        "See your PC's real screen and control it from your phone.",
        """Remote desktop shows your PC's real screen on your phone and lets you use the mouse and keyboard on it, for any program.

## Starting a session
1. Open **Tools > Remote desktop** in the mobile app and choose your paired PC.
2. The PC shows a box with a 4-digit code and asks **Yes / No**. Nothing is shown or controlled before a Yes.
3. A banner stays on top of every window on the PC while the session runs. Clicking it ends the session.
4. After a first Yes the PC can ask "Trust this phone?". A trusted phone starts later without the question (the banner stays).

## Who is in control
- **Manual**: you drive. AI tasks wait.
- **AI**: the AI drives and you watch what it does on the screen. Your input is refused until you pause it.
- **Collaborative**: the AI works; the first touch by you pauses it, and you can resume it.
You can pause, resume, stop or take over at any time. Emergency Stop ends the session.

## Safety
- Risky input (Enter in a terminal, deleting, admin tools, payment-looking pages) asks you first on the phone.
- Sessions end after 4 hours, or after 30 minutes idle without an AI task.
- Every session is recorded in an audit log (never your typed text or pictures).
- Revoking the PC ends its session.""",
    ),
    (
        "commands",
        "command-examples",
        "What you can ask",
        "Example requests by category. Availability depends on your PC and permissions.",
        """Write requests in your own words (English, Urdu or Roman Urdu). Examples:

## Apps and windows
- "Open Chrome" · "Close Notepad" · "Snap VS Code to the left" · "List open windows"

## Files and folders
- "List my Downloads folder" · "Search for invoice PDFs from last week" · "Zip the Reports folder" · "Send me report.pdf"
- Deleting goes to the Recycle Bin and asks for approval.

## Browser
- "Search YouTube for flutter tutorials" · "List my open tabs" · "Open a new tab with example.com"
- Needs the NeuroDesk browser extension.

## Terminal and system
- "Show my disk space" · "Check what software needs updates" · "Open a terminal in my project folder"
- Terminal commands always need your approval.

## E-mail and forms
- "Summarise today's Outlook mail" (Outlook must be open)
- Form automation fills fields from details you saved and asks before submitting.

Anything risky is shown to you first. Nothing here is guaranteed on every PC: if something fails, the result says why.""",
    ),
    (
        "security",
        "security-and-privacy",
        "Security and privacy",
        "How your account, devices and data are protected.",
        """- **Accounts** use a verified e-mail and a password stored only as a hash.
- **Devices** are paired by QR code. Each PC gets its own credential, which you can revoke at any time under Devices.
- **Permissions**: sensitive and dangerous actions need your approval, and decisions are recorded in your activity history.
- **Payments**: you pay by bank transfer and upload a receipt picture. We never ask for your card or bank password.
- **Support pictures** you attach are visible only to you and the support team.
- Staff actions on your account (for example approving a payment) are recorded in an audit log.""",
    ),
    (
        "troubleshooting",
        "troubleshooting",
        "Troubleshooting",
        "Common problems and fixes.",
        """## My PC shows offline
Make sure the PC is on, has internet, and the NeuroDesk agent is running. Restart the agent and wait a minute.

## I cannot sign in
Check your e-mail and password. If you never verified your e-mail, request a new code. A suspended account shows a message: contact support.

## A command failed
Open the task in History to read the reason. Common causes: the app is not installed, you denied the permission, or the path does not exist.

## Browser commands do nothing
The NeuroDesk browser extension must be installed and the browser open.

## My payment is not active yet
Bank transfers are verified by an admin within 24 to 48 hours. You get a notification when it is approved or rejected. If it is rejected, the reason is shown and you can upload a clearer receipt.

Still stuck? Open **Support** and create a ticket. You can attach a screenshot.""",
    ),
    (
        "billing",
        "how-to-subscribe",
        "How to subscribe and pay",
        "Choose a plan, pay by bank transfer, upload your receipt.",
        """1. Open **Subscription** (website or mobile app) and choose a plan. Plans are billed monthly.
2. You see the bank account details and the exact amount to send.
3. Pay from your bank or wallet app.
4. Upload a clear picture of the receipt and enter the transaction reference.
5. An admin checks the receipt against the bank account. Your subscription is **activated within 24 to 48 hours**, and you get a notification.

## Good to know
- The same receipt picture cannot be used twice.
- If a receipt is rejected, the reason is shown and you can submit a new one.
- Cancelling keeps your plan until the end of the period you paid for.""",
    ),
]

FAQS = [
    (
        "How long does it take to activate my subscription?",
        "Within 24 to 48 hours after you upload your receipt, once an admin has verified the payment.",
    ),
    (
        "How do I pay?",
        "By bank transfer to the account shown on the payment page. Then upload a picture of the receipt.",
    ),
    (
        "Can I see my PC's screen from my phone?",
        "Yes. Remote desktop shows the real screen and lets you control the mouse and keyboard, after you approve it on the PC.",
    ),
    (
        "Can I send feedback or rate the app?",
        "Yes. Send a star rating and a message from Help & Support in the mobile app, or from the Support page on this website.",
    ),
    ("Can I use NeuroDesk on more than one PC?", "Yes, up to the device limit of your plan."),
    (
        "Can the website control my PC?",
        "No. Only the mobile app, through the server and your paired Windows agent, can control your PC.",
    ),
    ("What if my receipt is rejected?", "You will see the reason. Submit a clearer receipt or contact support."),
    ("Can I cancel?", "Yes. Your plan stays active until the end of the period you already paid for."),
]


def seed(db: Session) -> None:
    if db.query(SubscriptionPlan).count() == 0:
        for plan in PLANS:
            p = dict(plan)
            feats = p.pop("features")
            db.add(SubscriptionPlan(features_json=json.dumps(feats), **p))
    if db.query(DocCategory).count() == 0:
        cats = {}
        for i, (slug, name) in enumerate(CATEGORIES):
            c = DocCategory(slug=slug, name=name, sort_order=i)
            db.add(c)
            cats[slug] = c
        db.flush()
    cat_ids = {c.slug: c.id for c in db.query(DocCategory).all()}
    have = {a.slug for a in db.query(DocArticle).all()}
    for i, (cat, slug, title, summary, body) in enumerate(
        ARTICLES
    ):  # adds guides that shipped after the first start; edited ones are never touched
        if slug not in have and cat in cat_ids:
            db.add(
                DocArticle(
                    category_id=cat_ids[cat],
                    slug=slug,
                    title=title,
                    summary=summary,
                    body_md=body,
                    status="published",
                    sort_order=i,
                )
            )
    if db.query(Faq).count() == 0:
        for i, (q, a) in enumerate(FAQS):
            db.add(Faq(question=q, answer=a, sort_order=i))
    db.commit()
