"""Typed value rules and model-assisted field mapping (Phase 9). Pure functions: no browser, no network."""

import json
from types import SimpleNamespace as NS

from app.services import form_mapper, form_values as fv


def test_phone_gets_country_code():
    for raw in (
        "0300 1234567",
        "300-1234567",
        "92 300 1234567",
        "+92 300 1234567",
        "(+92) 300 1234567",
        "0092 300 1234567",
    ):
        assert fv.phone(raw) == "+923001234567", raw
    assert fv.phone("+44 20 7946 0958") == "+442079460958"
    assert fv.phone("12345") is None and fv.phone("call me") is None


def test_cnic_format():
    assert fv.cnic("3520112345671") == "35201-1234567-1"
    assert fv.cnic("35201 1234567 1") == "35201-1234567-1"
    assert fv.cnic("35201-1234567-1", dashed=False) == "3520112345671"
    assert fv.cnic("12345") is None


def test_dates_are_read_and_written_in_the_sites_format():
    assert fv.parse_date("12/03/2001").isoformat() == "2001-03-12"  # day first
    assert fv.parse_date("03/25/2001").isoformat() == "2001-03-25"  # only a month-first reading is possible
    assert fv.parse_date("12 March 2001").isoformat() == "2001-03-12"
    assert fv.parse_date("March 12, 2001").isoformat() == "2001-03-12"
    assert fv.parse_date("31/02/2001") is None
    assert fv.date_format_of("DD/MM/YYYY") == "%d/%m/%Y" and fv.date_format_of("yyyy-mm-dd") == "%Y-%m-%d"
    assert fv.date_format_of("Date of birth") is None
    assert fv.normalize("date", "Date of birth", {}, "12 March 2001")[0] == "2001-03-12"
    assert fv.normalize("text", "Date of birth", {"placeholder": "DD/MM/YYYY"}, "2001-03-12")[0] == "12/03/2001"
    assert (
        fv.normalize("text", "Date of birth", {}, "12 March 2001")[0] == "12 March 2001"
    )  # no stated format: left alone


def test_normalize_other_types():
    assert fv.normalize("email", "Email", {}, " Zain@Example.COM ")[0] == "zain@example.com"
    assert fv.normalize("number", "Age", {}, "1,000")[0] == "1000"
    assert fv.normalize("tel", "Mobile", {}, "03001234567") == ("+923001234567", "phone: written as +923001234567")
    assert fv.normalize("text", "CNIC", {}, "3520112345671")[0] == "35201-1234567-1"
    assert fv.normalize("text", "CNIC", {"placeholder": "3520112345671"}, "35201-1234567-1")[0] == "3520112345671"
    assert fv.normalize("text", "Full name", {}, "Zain U")[0] == "Zain U"
    assert fv.normalize("checkbox", "Agree", {}, True) == (True, None)
    # a site pattern that wants the number as typed wins
    assert fv.normalize("tel", "Phone", {"pattern": "0\d{10}"}, "03001234567")[0] == "03001234567"


def test_unreadable_values_are_left_alone():
    assert fv.normalize("tel", "Phone", {}, "ask me later")[0] == "ask me later"
    assert fv.normalize("date", "Date", {}, "soon")[0] == "soon"


def test_fuzzy_option_never_invents():
    opts = ["Pakistan", "Palestine", "India", "United Kingdom"]
    assert fv.fuzzy_option(opts, "pakistan") == "Pakistan"
    assert fv.fuzzy_option(opts, "Pakistn") == "Pakistan"
    assert fv.fuzzy_option(opts, "kingdom") == "United Kingdom"
    assert fv.fuzzy_option(opts, "Pa") is None  # two options contain it, so no choice is made
    assert fv.fuzzy_option(opts, "Germany") is None
    assert fv.fuzzy_option([], "x") is None and fv.fuzzy_option(opts, "") is None


def test_confidence_scores():
    assert fv.score("exact") == 1.0 and fv.score("semantic") == 0.75 and fv.score("0.62") == 0.62
    assert fv.score(None) is None and fv.score("weird") is None and fv.score("7") == 1.0


# ---------------------------------------------------------------- the model mapper


def _field(key, label, ftype="text"):
    return NS(stable_key=key, label=label, field_type=ftype)


def test_mapper_only_uses_known_fields_and_saved_labels():
    saved = [NS(label="Phone", value="+923001234567"), NS(label="University", value="Riphah")]
    fields = [
        _field("mobile_no", "Mobile No. *"),
        _field("inst", "Name of institution"),
        _field("fav", "Favourite colour"),
    ]

    def ask(messages, max_tokens=0):
        assert "+923001234567" not in json.dumps(messages) and "Riphah" not in json.dumps(
            messages
        )  # values never leave the PC
        return json.dumps(
            {
                "matches": [
                    {"field_id": "mobile_no", "detail": "Phone", "confidence": 0.93},
                    {"field_id": "inst", "detail": "University", "confidence": 0.7},
                    {"field_id": "fav", "detail": "Salary", "confidence": 0.9},  # not a saved detail
                    {"field_id": "ghost", "detail": "Phone", "confidence": 0.9},  # not a field
                    {"field_id": "inst", "detail": "Phone", "confidence": 0.9},  # already matched
                ]
            }
        )

    out = form_mapper.suggest(fields, {}, saved, ask=ask)
    assert [(f.stable_key, i.label, c) for f, i, c in out] == [
        ("mobile_no", "Phone", 0.93),
        ("inst", "University", 0.7),
    ]


def test_mapper_drops_unsure_and_survives_bad_replies():
    saved = [NS(label="Phone", value="1")]
    f = [_field("a", "A")]
    assert (
        form_mapper.suggest(
            f,
            {},
            saved,
            ask=lambda m, max_tokens=0: json.dumps(
                {"matches": [{"field_id": "a", "detail": "Phone", "confidence": 0.3}]}
            ),
        )
        == []
    )
    for bad in (
        None,
        "not json",
        "[]",
        json.dumps({"matches": "x"}),
        json.dumps({"matches": [1, {"field_id": "a", "detail": "Phone", "confidence": "high"}]}),
    ):
        assert form_mapper.suggest(f, {}, saved, ask=lambda m, max_tokens=0, b=bad: b) == []

    def boom(m, max_tokens=0):
        raise RuntimeError("model down")

    assert form_mapper.suggest(f, {}, saved, ask=boom) == []
    assert form_mapper.suggest([], {}, saved, ask=boom) == [] and form_mapper.suggest(f, {}, [], ask=boom) == []
