"""Typed value rules for form filling: a value is put into the shape the field expects before it is written.

Nothing is invented here. A value that cannot be read as the field's type is returned unchanged (and local validation
then flags it); a choice that matches no option closely is not replaced by a guess."""
import difflib
import re
from datetime import date, datetime
from typing import Optional

_MONTHS = {m: i for i, m in enumerate(["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], 1)}
_PHONE_LABEL = re.compile(r"phone|mobile|\bcell\b|whatsapp|contact (no|number)|telephone", re.I)
_CNIC_LABEL = re.compile(r"\bcnic\b|\bnic\b|national (id|identity)|id card", re.I)
_DATE_LABEL = re.compile(r"date|\bdob\b|birthday|born", re.I)
DEFAULT_COUNTRY = "92"  # Pakistan

# a date format spelled the way sites write it: DD/MM/YYYY, mm-dd-yyyy, YYYY.MM.DD …
_FMT = re.compile(r"\b(dd|mm|yyyy|yy)([/.\-\s])(dd|mm|yyyy|yy)\2(dd|mm|yyyy|yy)\b", re.I)


def phone(raw: str, country: str = DEFAULT_COUNTRY) -> Optional[str]:
    """+923001234567 from 0300 1234567, 300-1234567, 92 300 1234567, (+92) 300 1234567 … None if it is not a phone number."""
    s = str(raw or "").strip()
    plus = s.startswith("+") or s.startswith("(+")
    digits = re.sub(r"\D", "", s)
    if not 7 <= len(digits) <= 15:
        return None
    if s.startswith("00"):
        digits, plus = digits[2:], True
    if plus:
        return "+" + digits
    if digits.startswith(country) and len(digits) >= len(country) + 9:
        return "+" + digits
    if digits.startswith("0"):
        digits = digits[1:]
    return "+" + country + digits if len(digits) == 10 else None


def cnic(raw: str, dashed: bool = True) -> Optional[str]:
    digits = re.sub(r"\D", "", str(raw or ""))
    if len(digits) != 13:
        return None
    return f"{digits[:5]}-{digits[5:12]}-{digits[12]}" if dashed else digits


def number(raw: str) -> Optional[str]:
    s = re.sub(r"[,\s_]", "", str(raw or ""))
    return s if re.fullmatch(r"-?\d+(\.\d+)?", s) else None


def parse_date(raw: str) -> Optional[date]:
    """Reads 2001-03-12, 12/03/2001 (day first, as is usual in Pakistan), 12 March 2001, March 12, 2001."""
    s = str(raw or "").strip().rstrip(".")
    m = re.fullmatch(r"(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})", s)
    try:
        if m:
            return date(int(m[1]), int(m[2]), int(m[3]))
        m = re.fullmatch(r"(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})", s)
        if m:
            d, mo = int(m[1]), int(m[2])
            if mo > 12 and d <= 12:  # clearly month-first
                d, mo = mo, d
            return date(int(m[3]), mo, d)
        m = re.fullmatch(r"(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]{3,9}),?\s+(\d{4})", s)
        if m and m[2][:3].lower() in _MONTHS:
            return date(int(m[3]), _MONTHS[m[2][:3].lower()], int(m[1]))
        m = re.fullmatch(r"([A-Za-z]{3,9})\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})", s)
        if m and m[1][:3].lower() in _MONTHS:
            return date(int(m[3]), _MONTHS[m[1][:3].lower()], int(m[2]))
    except ValueError:
        return None
    return None


def date_format_of(*hints: str) -> Optional[str]:
    """The strftime format a site asks for, from its placeholder / description / label ("DD/MM/YYYY"); None if it does not say."""
    for h in hints:
        m = _FMT.search(str(h or ""))
        if m:
            sep = m[2] if m[2].strip() else " "
            token = {"dd": "%d", "mm": "%m", "yyyy": "%Y", "yy": "%y"}
            return sep.join(token[m[i].lower()] for i in (1, 3, 4))
    return None


def fuzzy_option(options: list, value) -> Optional[str]:
    """The option the value means, or None. Exact (ignoring case and punctuation), one option containing it, then a close
    spelling (0.84+ similarity, and clearly better than the next one). Never picks between two equally good options."""
    def n(x):
        return re.sub(r"[^a-z0-9]+", " ", str(x).lower()).strip()
    want = n(value)
    if not want or not options:
        return None
    for o in options:
        if n(o) == want:
            return o
    hits = [o for o in options if want in n(o) or (len(n(o)) > 3 and n(o) in want)]
    if len(hits) == 1:
        return hits[0]
    scored = sorted(((difflib.SequenceMatcher(None, want, n(o)).ratio(), o) for o in options), reverse=True)
    if scored[0][0] >= 0.84 and (len(scored) == 1 or scored[0][0] - scored[1][0] >= 0.08):
        return scored[0][1]
    return None


def normalize(field_type: str, label: str, meta: dict, value):
    """(value, note). note says what was changed, for the review ("phone: added +92"), or None."""
    if not isinstance(value, str):
        return value, None
    v = value.strip()
    if not v:
        return v, None
    label = label or ""
    hints = (meta.get("placeholder"), meta.get("description"), label, meta.get("pattern"))
    if field_type == "email":
        out = v.lower()
        return out, ("email: lower-cased" if out != value else None)
    if field_type == "number":
        out = number(v)
        return (out, "number: removed separators") if out and out != v else (v, None)
    if field_type == "tel" or _PHONE_LABEL.search(label):
        if v.startswith("+") and not re.search(r"[^\d\s\-\(\)\+]", v):
            return v, None  # already has country code and formatting
        out = phone(v)
        if out and meta.get("pattern") and not _fits(meta["pattern"], out) and _fits(meta["pattern"], v):
            return v, None  # the site's own pattern wants the number as typed
        return (out, f"phone: written as {out}") if out and out != v else (v, None)
    if _CNIC_LABEL.search(label) and field_type in ("text", "tel", "number", "textarea"):
        placeholder = str(meta.get("placeholder") or "")
        dashed = "-" in placeholder or not re.fullmatch(r"[\dXx_#]+", placeholder or "x-")
        out = cnic(v, dashed)
        return (out, f"ID number: written as {out}") if out and out != v else (v, None)
    if field_type == "date" or (field_type in ("text", "textarea") and _DATE_LABEL.search(label) and date_format_of(*hints)):
        d = parse_date(v)
        if d is None:
            return v, None
        fmt = "%Y-%m-%d" if field_type == "date" else (date_format_of(*hints) or "%Y-%m-%d")
        out = d.strftime(fmt)
        return (out, f"date: written as {out}") if out != v else (v, None)
    return v, None


def _fits(pattern: str, value: str) -> bool:
    try:
        return re.fullmatch(pattern, value) is not None
    except re.error:
        return True


# --- confidence ---------------------------------------------------------------------------------------------------

LOW_CONFIDENCE = 0.8
_LEGACY = {"exact": 1.0, "semantic": 0.75, "none": 0.0}


def score(conf) -> Optional[float]:
    """A number in 0..1 for what is stored (old rows hold "exact" / "semantic"; new ones a number as text)."""
    if conf is None or conf == "":
        return None
    if str(conf) in _LEGACY:
        return _LEGACY[str(conf)]
    try:
        return max(0.0, min(1.0, float(conf)))
    except (TypeError, ValueError):
        return None
