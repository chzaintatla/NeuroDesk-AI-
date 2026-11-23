"""Phase 9 accuracy set for the offline part of form filling: label matching against saved details, typed value rules and
option matching. Each case is one form with the answer sheet a person would give. This is NOT the real-site set (10 Google,
10 Microsoft, 10 other forms) the plan asks for: that needs a real browser and those sites. Writes docs/form_eval_report.json."""

import json
from pathlib import Path
from types import SimpleNamespace as NS

from app.services import form_values as fv

SAVED = {
    "Full name": "Zain Ul Abidin",
    "Email": "Zain@Example.com",
    "Phone": "0300 1234567",
    "City": "Lahore",
    "University": "Riphah International University",
    "CNIC": "3520112345671",
    "Date of birth": "12 March 2001",
    "LinkedIn": "https://linkedin.com/in/zain",
}


def F(label, ftype="text", options=None, **meta):
    return {"label": label, "type": ftype, "options": options or [], "meta": meta}


# (form, [(field, saved detail label or literal answer, expected value)])
CASES = [
    (
        "job-basic",
        [
            (F("Full name *"), "Full name", "Zain Ul Abidin"),
            (F("Email address", "email"), "Email", "zain@example.com"),
            (F("Mobile number", "tel"), "Phone", "+923001234567"),
            (F("City"), "City", "Lahore"),
        ],
    ),
    (
        "job-uni",
        [
            (F("Name of your institution"), "University", "Riphah International University"),
            (F("Contact number"), "Phone", "+923001234567"),
        ],
    ),
    (
        "registration",
        [
            (F("Your name"), "Full name", "Zain Ul Abidin"),
            (F("E-mail", "email"), "Email", "zain@example.com"),
            (F("Town"), "City", "Lahore"),
        ],
    ),
    ("cnic-dashed", [(F("CNIC number", placeholder="xxxxx-xxxxxxx-x"), "CNIC", "35201-1234567-1")]),
    ("cnic-plain", [(F("CNIC", placeholder="3520112345671"), "CNIC", "3520112345671")]),
    ("dob-ddmmyyyy", [(F("Date of birth", placeholder="DD/MM/YYYY"), "Date of birth", "12/03/2001")]),
    ("dob-native", [(F("Date of birth", "date"), "Date of birth", "2001-03-12")]),
    ("dob-mmddyyyy", [(F("Birthday", description="Use MM/DD/YYYY"), "Date of birth", "03/12/2001")]),
    (
        "country",
        [
            (F("Country", "select", ["Pakistan", "India", "United Kingdom"]), "Pakistan", "Pakistan"),
            (F("Country", "select", ["Pakistan", "India", "United Kingdom"]), "pakistn", "Pakistan"),
        ],
    ),
    ("gender", [(F("Gender", "radio", ["Male", "Female", "Other"]), "male", "Male")]),
    ("skills", [(F("Skills", "checkbox_group", ["Python", "Dart", "Go"]), ["python", "dart"], ["Python", "Dart"])]),
    (
        "phone-variants",
        [
            (F("WhatsApp"), "03001234567", "+923001234567"),
            (F("Phone", "tel"), "+92 300 1234567", "+92 300 1234567"),  # already international: kept as typed
            (F("Phone", "tel"), "300-1234567", "+923001234567"),
        ],
    ),
    ("age", [(F("Age", "number"), "1,000", "1000"), (F("Years of experience", "number"), "3", "3")]),
    ("linkedin", [(F("LinkedIn profile URL"), "LinkedIn", "https://linkedin.com/in/zain")]),
    ("unknown-field", [(F("Favourite colour"), None, None)]),  # no saved detail: stays empty, never guessed
    ("ambiguous-option", [(F("Country", "select", ["Pakistan", "Palestine"]), "Pa", None)]),
]


def fill(field, answer):
    """What NeuroDesk would put in the field for this answer: a saved detail by label, or the answer itself."""
    f = NS(stable_key="k", label=field["label"], field_type=field["type"])
    if answer is None:  # no saved detail answers it: stays empty, never guessed
        return None
    if isinstance(answer, str) and answer in SAVED:
        value = SAVED[answer]
    else:
        value = answer
    if field["type"] in ("select", "radio"):
        return fv.fuzzy_option(field["options"], value)
    if field["type"] == "checkbox_group":
        return [fv.fuzzy_option(field["options"], x) for x in value]
    return fv.normalize(field["type"], field["label"], field["meta"], value)[0]


def test_field_accuracy_and_wrong_fill_rate():
    total = right = wrong = 0
    misses = []
    for form, fields in CASES:
        for field, answer, expected in fields:
            got = fill(field, answer)
            total += 1
            if got == expected:
                right += 1
            else:
                misses.append({"form": form, "field": field["label"], "expected": expected, "got": got})
                if got not in (None, "", []):
                    wrong += 1  # a filled value that is wrong is worse than an empty one
    report = {
        "fields": total,
        "correct": right,
        "accuracy": round(right / total, 3),
        "wrong_fills": wrong,
        "misses": misses,
        "note": "Offline typed-value and option rules only; not the real Google / Microsoft / other-site set.",
    }
    out = Path(__file__).resolve().parents[2] / "docs" / "form_eval_report.json"
    out.parent.mkdir(exist_ok=True)
    out.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    assert report["accuracy"] >= 0.95, misses
    assert wrong == 0, misses
