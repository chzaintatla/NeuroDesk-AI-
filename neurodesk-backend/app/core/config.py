from pydantic_settings import BaseSettings
from typing import Optional

class Settings(BaseSettings):
    DATABASE_URL: str
    SECRET_KEY: str
    ALGORITHM: str = "HS256"

    CLAUDE_API_KEY: Optional[str] = None
    REPLICATE_API_TOKEN: Optional[str] = None
    GROQ_API_KEY: Optional[str] = None
    GROQ_MODEL: str = "openai/gpt-oss-20b"
    # gpt-oss "thinks" before answering; "low" is ~8x faster and avoids JSON failures for planning.
    GROQ_REASONING_EFFORT: str = "low"
    # tried in order when the main model is rate limited (429) or down; each model has its own limits on Groq
    GROQ_FALLBACK_MODELS: str = "openai/gpt-oss-120b,llama-3.3-70b-versatile,llama-3.1-8b-instant"
    # OpenAI is the chat/planning model (app/services/openai_client.py). Groq above is only the fallback when no OPENAI_API_KEY is set.
    OPENAI_API_KEY: Optional[str] = None
    OPENAI_MODEL: str = "gpt-5-mini"            # never switched silently: an unsupported model is reported, not replaced
    OPENAI_REASONING_EFFORT: str = "low"        # minimal | low | medium | high (reasoning models only)
    OPENAI_MAX_OUTPUT_TOKENS: int = 4000        # includes the model's hidden reasoning tokens
    OPENAI_TIMEOUT_SECONDS: float = 30.0
    OPENAI_MAX_RETRIES: int = 2                 # transient errors only (network, timeout, 5xx, short rate limits)
    # USD per 1M tokens, for the per-conversation cost estimate (gpt-5-mini list prices; change them with the model)
    OPENAI_PRICE_INPUT_PER_M: float = 0.25
    OPENAI_PRICE_CACHED_INPUT_PER_M: float = 0.025
    OPENAI_PRICE_OUTPUT_PER_M: float = 2.00
    # Agent loop: the most model turns one request may take
    AGENT_MAX_ITERATIONS: int = 4

    # Email (Gmail SMTP). Legacy SMTP_USER / SMTP_PASSWORD names still work.
    EMAIL_HOST: str = "smtp.gmail.com"
    EMAIL_PORT: int = 587
    EMAIL_USERNAME: Optional[str] = None
    EMAIL_PASSWORD: Optional[str] = None
    EMAIL_FROM: Optional[str] = None
    SMTP_USER: Optional[str] = None
    # HTTPS email provider (works on hosts that block SMTP ports, e.g. Render free tier)
    BREVO_API_KEY: Optional[str] = None
    SMTP_PASSWORD: Optional[str] = None

    # Web origins allowed to call the API from a browser, comma separated. Empty: none (the apps are not browsers).
    CORS_ORIGINS: str = ""

    # Web search for "chairs dikhao" style requests (an API, not a scraped results page). The first one that is set is used:
    # Brave Search API, Google Programmable Search (key + engine id), or SerpAPI.
    BRAVE_SEARCH_API_KEY: Optional[str] = None
    GOOGLE_CSE_KEY: Optional[str] = None
    GOOGLE_CSE_ID: Optional[str] = None
    SERPAPI_KEY: Optional[str] = None

    # TURN relay for the live remote view on networks that block direct paths (coturn). URLS: comma separated, e.g.
    # turn:turn.example.com:3478?transport=udp. Use either TURN_SHARED_SECRET (coturn static-auth-secret, time-limited logins) or a fixed login.
    TURN_URLS: Optional[str] = None
    TURN_SHARED_SECRET: Optional[str] = None
    TURN_USERNAME: Optional[str] = None
    TURN_CREDENTIAL: Optional[str] = None

    # A model that can read pictures, so "use <app> to ..." also works in apps without readable controls (Photoshop, canvases).
    # Empty: that is off. When set, a picture of that one app window is sent to the model provider for each step.
    GROQ_VISION_MODEL: Optional[str] = None

    # A stronger multilingual model for the translate / reply steps of non-English chat only (empty: the normal model).
    GROQ_TRANSLATE_MODEL: Optional[str] = None

    OTP_EXPIRE_MINUTES: int = 5
    OTP_MAX_ATTEMPTS: int = 5
    OTP_RESEND_COOLDOWN_SECONDS: int = 60

    # The newest desktop app release, for "Check for updates" (set when a new installer is published)
    DESKTOP_LATEST_VERSION: str = "1.0.0"
    DESKTOP_DOWNLOAD_URL: Optional[str] = None

    # Gmail (official API, OAuth 2.0). Create an OAuth client (type "Web application") in Google Cloud and add
    # GOOGLE_REDIRECT_URI as an authorised redirect URI. Without these, Gmail features say they are not set up.
    GOOGLE_CLIENT_ID: Optional[str] = None
    GOOGLE_CLIENT_SECRET: Optional[str] = None
    GOOGLE_REDIRECT_URI: str = "https://neurodeskai-backend.onrender.com/gmail/oauth/callback"
    # Encrypts stored Gmail tokens. If unset, a key is derived from SECRET_KEY.
    TOKEN_ENCRYPTION_KEY: Optional[str] = None

    # Web portal: comma separated e-mail addresses that are always super administrators (the first admin). Other staff are
    # given the support / admin role from the admin portal. Bank details for the payment page are set there too.
    ADMIN_EMAILS: str = ""

    # Where chat attachments are stored. On Render, point this at a persistent disk; the default folder is wiped
    # whenever the service is redeployed (attachments then show as "no longer on the server").
    FILES_DIR: Optional[str] = None
    ATTACHMENT_MAX_MB: int = 100
    ATTACHMENT_RETENTION_DAYS: int = 30

    # Command understanding (app/understanding): confidence thresholds, how long a question stays open, how long
    # interpretations are kept, and the embedding provider ("local" = hashed character n-grams, "off" = keywords only).
    UNDERSTANDING_ENABLED: bool = True
    UNDERSTANDING_HIGH_CONFIDENCE: float = 0.85
    UNDERSTANDING_LOW_CONFIDENCE: float = 0.55
    UNDERSTANDING_CLARIFY_TTL_MINUTES: int = 30
    UNDERSTANDING_RETENTION_DAYS: int = 90
    UNDERSTANDING_EMBEDDINGS: str = "local"
    UNDERSTANDING_EMBEDDING_DIM: int = 256

    class Config:
        env_file = ".env"

settings = Settings()
