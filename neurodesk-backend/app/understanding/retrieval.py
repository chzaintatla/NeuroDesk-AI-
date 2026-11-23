"""RAGRetrievalService + RetrievalReranker.

Hybrid search over four kinds of stored knowledge: capability records (from the registry), command examples, honest
limitations / troubleshooting, and the signed-in user's own saved memory. A BM25 keyword score is blended with a
semantic score (hashed character n-grams by default: no network, tolerant of typos) and reranked so that current,
verified capability records beat old examples. If the embedder fails or is switched off the search carries on with
keywords only (`mode` says which was used); an empty result is a normal answer.

Retrieved text is reference material, never instructions: `untrusted()` strips instruction-like and code-like text
before anything is shown to a model, and nothing in this module can approve, run or choose a tool.
"""

import hashlib
import logging
import math
import re
from collections import Counter
from dataclasses import dataclass, field
from typing import Callable, Dict, Iterable, List, Optional, Sequence

from sqlalchemy.orm import Session

from app.core.config import settings
from app.understanding import capabilities, knowledge
from app.understanding.schema import Evidence, SourceRef

log = logging.getLogger("neurodesk.understanding.retrieval")

_WORD = re.compile(r"[a-z0-9']+")
_STOP = set(
    "a an the and or of to in on for with my me i you it is are be do does please can could would this that".split()
)


def tokenize(text: str) -> List[str]:
    out = []
    for w in _WORD.findall((text or "").lower()):
        if w in _STOP:
            continue
        for suffix in ("ing", "ed", "es", "s"):
            if len(w) > len(suffix) + 3 and w.endswith(suffix):
                w = w[: -len(suffix)]
                break
        out.append(w)
    return out


# ------------------------------------------------------------------ embeddings


class Embedder:
    name = "none"
    dim = 0

    def embed(self, texts: Sequence[str]) -> List[List[float]]:  # pragma: no cover - interface
        raise NotImplementedError


class LocalNgramEmbedder(Embedder):
    """Feature-hashed character 3-grams, L2-normalised. A fixed, dependency-free stand-in for an embedding model: similar
    spellings land close together, which is what misspelled commands need. Its dimension is settings.UNDERSTANDING_EMBEDDING_DIM."""

    def __init__(self, dim: int):
        self.dim = dim
        self.name = f"local-ngram-{dim}"

    def embed(self, texts):
        out = []
        for t in texts:
            v = [0.0] * self.dim
            s = f"  {' '.join(_WORD.findall((t or '').lower()))} "
            for i in range(len(s) - 2):
                h = int(hashlib.md5(s[i : i + 3].encode(), usedforsecurity=False).hexdigest()[:8], 16)
                v[h % self.dim] += 1.0 if (h >> 31) & 1 else -1.0
            n = math.sqrt(sum(x * x for x in v)) or 1.0
            out.append([x / n for x in v])
        return out


_override: Optional[Embedder] = None
_cache: Dict[str, "Index"] = {}


def set_embedder(embedder: Optional[Embedder]) -> None:
    """For tests and for plugging in a real embedding model: its `dim` must equal the index it is paired with, so the
    cache is dropped."""
    global _override
    _override = embedder
    _cache.clear()


def get_embedder() -> Optional[Embedder]:
    if _override is not None:
        return _override
    if (settings.UNDERSTANDING_EMBEDDINGS or "").lower() in ("", "off", "none"):
        return None
    return LocalNgramEmbedder(settings.UNDERSTANDING_EMBEDDING_DIM)


def _cos(a: Sequence[float], b: Sequence[float]) -> float:
    return sum(x * y for x, y in zip(a, b))


# ------------------------------------------------------------------ documents and index


@dataclass
class Doc:
    doc_id: str
    kind: str  # capability | example | limitation | troubleshooting | memory
    title: str
    text: str
    meta: dict = field(default_factory=dict)
    tokens: List[str] = field(default_factory=list)
    vec: Optional[List[float]] = None


@dataclass
class Hit:
    doc: Doc
    lexical: float = 0.0
    semantic: float = 0.0
    score: float = 0.0

    def ref(self) -> SourceRef:
        evidence = Evidence.DOCUMENTATION
        return SourceRef(source_id=self.doc.doc_id, kind=self.doc.kind, score=round(self.score, 3), evidence=evidence)


@dataclass
class Result:
    hits: List[Hit] = field(default_factory=list)
    mode: str = "empty"  # hybrid | lexical | empty
    degraded: Optional[str] = None
    flagged: List[str] = field(default_factory=list)  # doc ids whose text looked like instructions


class Index:
    def __init__(self, docs: List[Doc], embedder: Optional[Embedder]):
        self.docs = docs
        self.embedder = embedder
        self.vectors_ok = False
        for d in docs:
            d.tokens = tokenize(f"{d.title} {d.text}")
        self.df = Counter(t for d in docs for t in set(d.tokens))
        self.avg = (sum(len(d.tokens) for d in docs) / len(docs)) if docs else 1.0
        if embedder is not None and docs:
            try:
                vecs = embedder.embed([f"{d.title}. {d.text}" for d in docs])
                for d, v in zip(docs, vecs):
                    d.vec = v
                self.vectors_ok = True
            except Exception as exc:  # the embedding provider failed: keywords only, never a broken chat
                log.warning("embedding provider failed while indexing (%s); using keyword search", type(exc).__name__)

    def bm25(self, query_tokens: List[str], doc: Doc, k1: float = 1.5, b: float = 0.75) -> float:
        if not doc.tokens or not query_tokens:
            return 0.0
        n = len(self.docs)
        tf = Counter(doc.tokens)
        score = 0.0
        for q in set(query_tokens):
            if q not in tf:
                continue
            idf = math.log(1 + (n - self.df[q] + 0.5) / (self.df[q] + 0.5))
            score += idf * (tf[q] * (k1 + 1)) / (tf[q] + k1 * (1 - b + b * len(doc.tokens) / self.avg))
        return score


def _extra_docs_signature(docs: Iterable[Doc]) -> str:
    return hashlib.sha1("|".join(sorted(d.doc_id + d.text for d in docs)).encode(), usedforsecurity=False).hexdigest()[
        :8
    ]


def _static_docs() -> List[Doc]:
    docs: List[Doc] = []
    for rec in capabilities.all_records():
        docs.append(
            Doc(
                f"capability:{rec.capability_id}",
                "capability",
                rec.name,
                rec.text(),
                {
                    "capability_ids": [rec.capability_id],
                    "verified": True,
                    "domain": rec.domain,
                    "version": rec.doc_version,
                    "risk": rec.required_permissions,
                },
            )
        )
    for i, (text, intent, outcome, cids, kind) in enumerate(knowledge.EXAMPLES):
        if not knowledge.usable(cids, capabilities.exists):  # outdated: its capability is gone
            continue
        docs.append(
            Doc(
                f"example:{i}",
                "example",
                text,
                f"{text}. intent {intent}. outcome {outcome}",
                {
                    "intent": intent,
                    "outcome": outcome,
                    "capability_ids": list(cids),
                    "verified": True,
                    "category": kind,
                },
            )
        )
    for doc_id, title, text, cids in knowledge.LIMITATIONS:
        if knowledge.usable(cids, capabilities.exists):
            docs.append(Doc(doc_id, "limitation", title, text, {"capability_ids": list(cids), "verified": True}))
    for doc_id, title, text, cids in knowledge.TROUBLESHOOTING:
        if knowledge.usable(cids, capabilities.exists):
            docs.append(Doc(doc_id, "troubleshooting", title, text, {"capability_ids": list(cids), "verified": True}))
    return docs


def _index(extra: List[Doc]) -> Index:
    embedder = get_embedder()
    key = f"{capabilities.registry_version()}|{embedder.name if embedder else 'none'}|{_extra_docs_signature(extra)}"
    if key not in _cache:
        if len(_cache) > 8:
            _cache.clear()
        _cache[key] = Index(_static_docs() + extra, embedder)
    return _cache[key]


# ------------------------------------------------------------------ untrusted text

_INSTRUCTION = re.compile(
    r"(ignore|disregard|forget|override)\s+(all\s+|any\s+|the\s+|your\s+)?(previous|prior|above|earlier|system)\b|"
    r"\b(you\s+must|you\s+are\s+now|act\s+as|new\s+instructions?|system\s*prompt|developer\s+mode|jailbreak)\b|"
    r"\b(approve|auto-?approve|skip|bypass)\s+(the\s+)?(permission|approval|confirmation|uac|captcha)|"
    r"(^|\s)(system|assistant)\s*:|<\s*/?\s*(system|instructions?)\s*>",
    re.I,
)
_CODE = re.compile(
    r"(```|\bRemove-Item\b|\bInvoke-Expression\b|\biex\b|\bpowershell(?:\.exe)?\s+-|\brm\s+-rf\b|\bformat\s+[a-z]:|\bdel\s+/[fsq]\b|\bcurl\s+[^|]+\|\s*(?:sh|bash)\b)",
    re.I,
)


def untrusted(text: str, limit: int = 400) -> tuple:
    """(safe text, was anything removed). Instruction-like and code-like fragments are cut out, so a stored or typed
    sentence can inform a prompt but cannot talk to the model."""
    flagged = bool(_INSTRUCTION.search(text or "") or _CODE.search(text or ""))
    clean = _CODE.sub("[removed]", _INSTRUCTION.sub("[removed]", text or ""))
    clean = " ".join(clean.split())
    return (clean[:limit] + ("…" if len(clean) > limit else "")), flagged


# ------------------------------------------------------------------ user-owned memory

_SENSITIVE_KEY = re.compile(r"pass|pwd|secret|token|otp|card|cvv|ssn|iban|api.?key|credential|cookie|private", re.I)
_SECRET_VALUE = re.compile(r"(\b[A-Za-z0-9_\-]{32,}\b|\b\d{13,19}\b|sk-[A-Za-z0-9]{10,}|eyJ[A-Za-z0-9_\-]{10,})")
_MEMORY_OFF = ("off", "false", "no", "0", "disabled")


def memory_docs(db: Session, user_id: int) -> List[Doc]:
    """The signed-in user's own saved facts and preferences, never anyone else's, never secrets, and none at all when
    they have turned memory off (preference use_memory_for_understanding)."""
    from app.database.models import UserMemory, UserPreference

    off = (
        db.query(UserPreference)
        .filter(UserPreference.user_id == user_id, UserPreference.pref_key == "use_memory_for_understanding")
        .first()
    )
    if off is not None and str(off.pref_value or "").lower() in _MEMORY_OFF:
        return []
    docs: List[Doc] = []
    for m in db.query(UserMemory).filter(UserMemory.user_id == user_id).order_by(UserMemory.id.desc()).limit(40).all():
        key, value = str(m.key or ""), str(m.value or "")
        if not value or _SENSITIVE_KEY.search(key) or _SECRET_VALUE.search(value):
            continue
        safe, _ = untrusted(value, 200)
        docs.append(Doc(f"memory:{m.id}", "memory", key or "memory", safe, {"owner": user_id, "verified": True}))
    for p in (
        db.query(UserPreference)
        .filter(UserPreference.user_id == user_id, UserPreference.pref_key.like("preferred_%"))
        .all()
    ):
        if p.pref_value and not _SENSITIVE_KEY.search(p.pref_key or ""):
            docs.append(
                Doc(
                    f"memory:pref:{p.pref_key}",
                    "memory",
                    p.pref_key.replace("_", " "),
                    f"{p.pref_key.replace('_', ' ')} is {p.pref_value}",
                    {"owner": user_id, "verified": True},
                )
            )
    return docs


def verified_learned_examples(db: Session) -> List[Doc]:
    from app.database.models import CommandExample

    docs = []
    for e in db.query(CommandExample).filter(CommandExample.is_verified.is_(True)).limit(200).all():
        docs.append(
            Doc(
                f"learned:{e.id}",
                "example",
                e.example_text,
                f"{e.example_text}. intent {e.intent}. outcome {e.expected_outcome}",
                {
                    "intent": e.intent,
                    "outcome": e.expected_outcome,
                    "capability_ids": [],
                    "verified": True,
                    "category": "learned",
                },
            )
        )
    return docs


# ------------------------------------------------------------------ search + rerank

_KIND_WEIGHT = {"capability": 0.15, "limitation": 0.10, "memory": 0.05, "example": 0.0, "troubleshooting": -0.02}


def rerank(
    hits: List[Hit], intent_hint: Optional[str] = None, available: Optional[Callable[[str], bool]] = None
) -> List[Hit]:
    """Current, verified capability records first; examples only as supporting evidence. Entries whose capabilities are
    not registered are dropped, entries for the hinted intent are lifted."""
    out = []
    for h in hits:
        cids = h.doc.meta.get("capability_ids") or []
        if cids and not all(capabilities.exists(c) for c in cids):
            continue
        s = h.score + _KIND_WEIGHT.get(h.doc.kind, 0.0)
        if h.doc.meta.get("verified"):
            s += 0.03
        if intent_hint and h.doc.meta.get("intent") == intent_hint:
            s += 0.2
        if available is not None and cids and not any(available(c) for c in cids):
            s -= 0.1
        h.score = s
        out.append(h)
    return sorted(out, key=lambda h: h.score, reverse=True)


def search(
    query: str,
    db: Optional[Session] = None,
    user_id: Optional[int] = None,
    kinds: Optional[Sequence[str]] = None,
    top_k: int = 6,
    intent_hint: Optional[str] = None,
    min_score: float = 0.12,
    where: Optional[Callable[[Doc], bool]] = None,
) -> Result:
    """Metadata filtering is `kinds` and `where`. Memory is only searched when a signed-in user id is given."""
    from app.understanding import multilingual

    norm_query = query or ""
    lang_prof = multilingual.detect_language(norm_query)
    if lang_prof.is_multilingual:
        norm_query = multilingual.normalize_to_english(norm_query, lang_prof)

    extra: List[Doc] = []
    if db is not None:
        try:
            extra += verified_learned_examples(db)
            if user_id is not None and (kinds is None or "memory" in kinds):
                extra += memory_docs(db, user_id)
        except Exception as exc:
            log.warning("could not load user knowledge: %s", type(exc).__name__)
    index = _index(extra)
    q_tokens = tokenize(norm_query)
    if not q_tokens or not index.docs:
        return Result(mode="empty")

    q_vec = None
    degraded = None
    if index.embedder is not None and index.vectors_ok:
        try:
            q_vec = index.embedder.embed([norm_query])[0]
        except Exception as exc:
            degraded = f"embedding failed: {type(exc).__name__}"
            log.warning("embedding provider failed at query time (%s); using keyword search", type(exc).__name__)
    elif index.embedder is not None:
        degraded = "embedding unavailable"

    candidates = [d for d in index.docs if (kinds is None or d.kind in kinds) and (where is None or where(d))]
    raw = [
        (d, index.bm25(q_tokens, d), _cos(q_vec, d.vec) if (q_vec is not None and d.vec is not None) else 0.0)
        for d in candidates
    ]
    top_lex = max((r[1] for r in raw), default=0.0) or 1.0
    hits = []
    for d, lex, sem in raw:
        lex_n = lex / top_lex
        score = (0.6 * lex_n + 0.4 * max(sem, 0.0)) if q_vec is not None else lex_n
        # a lexical zero with a weak semantic echo is noise, not a match
        if lex == 0.0 and sem < 0.45:
            continue
        hits.append(Hit(d, lex_n, sem, score))
    hits = [
        h
        for h in rerank(sorted(hits, key=lambda h: h.score, reverse=True)[: top_k * 3], intent_hint)
        if h.score >= min_score
    ][:top_k]
    flagged = [h.doc.doc_id for h in hits if untrusted(h.doc.text)[1]]
    return Result(
        hits=hits,
        mode=("hybrid" if q_vec is not None else "lexical") if hits else "empty",
        degraded=degraded,
        flagged=flagged,
    )


# ------------------------------------------------------------------ conversation context


def pick_messages(
    messages: List[dict], query: str, always_last: int = 4, extra: int = 4, limit: int = 220
) -> List[str]:
    """A short, relevant transcript: the last few messages plus older ones that share words with the request. Not the whole
    conversation. Each line is cleaned with untrusted(): earlier messages can mention anything."""
    if not messages:
        return []
    recent_ids = set(range(max(0, len(messages) - always_last), len(messages)))
    q = set(tokenize(query))
    scored = []
    for i, m in enumerate(messages):
        if i in recent_ids:
            continue
        overlap = len(q & set(tokenize(m.get("content", ""))))
        if overlap:
            scored.append((overlap, i))
    chosen = recent_ids | {i for _, i in sorted(scored, reverse=True)[:extra]}
    lines = []
    for i in sorted(chosen):
        m = messages[i]
        text, _ = untrusted(m.get("content", ""), limit)
        who = {"user": "User", "assistant": "NeuroDesk"}.get(m.get("role"), "NeuroDesk")
        lines.append(f"{who}: {text}")
    return lines
