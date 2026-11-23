"""Phase 14: the model-assisted half of multilingual chat, with a stand-in model (no network): other languages, safe translation of a command,
translation of a reply, which language a reply uses, and the whole path through the chat."""

import json

import pytest

from app.database.models import Message
from app.understanding import llm_language as ll, multilingual as ml
from test_understanding import Chat, add_apps, online  # noqa: F401  (the chat helper and fixtures)
from test_understanding import chat  # noqa: F401


def model(payload, calls=None):
    """A stand-in for the language model that answers with `payload` (a dict, or a function of the user message)."""

    def ask(messages, max_tokens=0, temperature=0.0, timeout=None, models=None):
        if calls is not None:
            calls.append(messages[-1]["content"])
        out = payload(messages[-1]["content"]) if callable(payload) else payload
        return json.dumps(out) if not isinstance(out, str) else out

    return ask


# ---------------------------------------------------------------- other languages


@pytest.mark.parametrize(
    "text,name",
    [
        ("افتح المفكرة من فضلك", "arabic"),
        ("नोटपैड खोलो", "hindi"),
        ("ওপেন করো নোটপ্যাড", "bengali"),
        ("打开记事本", "cjk"),
        ("Открой блокнот", "russian"),
        ("abre el bloc de notas por favor", "spanish"),
        ("ouvre le dossier mes fichiers pour moi", "french"),
        ("öffne bitte meinen Ordner", "german"),
        ("lütfen bilgisayarı yeniden başlat", "turkish"),
        ("tolong buka folder saya", "indonesian"),
    ],
)
def test_other_languages_are_recognised(text, name):
    assert ll.foreign_language(text) == name


@pytest.mark.parametrize(
    "text",
    [
        "open chrome",
        "notepad kholo",
        "نوٹ پیڈ کھولو",
        "کروم بند کرو",
        "open my downloads folder",
        "play lofi on youtube",
        "the file is in la carte",
        "",
        "mujhe vlc chahiye",
    ],
)
def test_english_and_urdu_are_not_taken_for_other_languages(text):
    assert ll.foreign_language(text) is None


def test_detection_profile_for_other_languages_and_urdu_unchanged():
    p = ml.detect_language("नोटपैड खोलो")
    assert p.is_multilingual and p.language == "other" and p.name == "hindi" and p.script == "native"
    p = ml.detect_language("abre el bloc de notas por favor")
    assert p.language == "other" and p.name == "spanish" and p.script == "latin"
    p = ml.detect_language("notepad kholo")
    assert p.language == "urdu" and p.script == "roman" and p.name == ""
    assert ml.detect_language("open chrome").is_multilingual is False


# ---------------------------------------------------------------- masking what must not change


def test_paths_urls_quotes_and_file_names_are_held_and_restored():
    text = 'open "my report.docx" in C:\\Users\\Zain\\Docs, see https://a.com/x?y=1 and mail zain@example.com, it\'s fine, run `ipconfig /all` or notes.txt'
    masked, held = ll.mask(text)
    assert "it's fine" in masked  # an apostrophe is not a quote
    for original in (
        '"my report.docx"',
        "C:\\Users\\Zain\\Docs",
        "https://a.com/x?y=1",
        "zain@example.com",
        "`ipconfig /all`",
        "notes.txt",
    ):
        assert original in held.values(), original
    assert ll.unmask(masked, held) == text
    assert ll.unmask(masked.replace("⟦1⟧", ""), held) is None  # a dropped token is caught
    assert ll.unmask("still ⟦9⟧ here", {}) is None  # an invented token is caught


# ---------------------------------------------------------------- translating a command

GOOD = {"english": "open notepad", "language": "arabic", "confidence": 0.93}


def test_a_good_translation_is_used():
    got = ll.translate_command("افتح المفكرة", ask=model(GOOD))
    assert got == {"english": "open notepad", "language": "arabic", "confidence": 0.93, "risk": "safe"}


def test_the_model_never_sees_paths_or_quoted_text_and_gets_them_back():
    seen = []
    got = ll.translate_command(
        '"my notes.txt" ko C:\\Users\\Zain\\Desktop se kholo',
        ask=model(
            lambda m: {
                "english": m.replace("ko", "").replace("se kholo", "") and "open ⟦1⟧ from ⟦2⟧",
                "language": "roman_urdu",
                "confidence": 0.9,
            },
            seen,
        ),
    )
    assert "my notes.txt" not in seen[0] and "Zain" not in seen[0] and "⟦1⟧" in seen[0]
    assert got["english"] == 'open "my notes.txt" from C:\\Users\\Zain\\Desktop'


@pytest.mark.parametrize(
    "bad,why",
    [
        ({"english": "open notepad", "language": "arabic", "confidence": 0.4}, "unsure"),
        ({"english": "open notepad", "language": "arabic", "confidence": "high"}, "confidence not a number"),
        ({"english": "open notepad", "language": "arabic"}, "no confidence"),
        ({"english": "open notepad", "confidence": 1.7}, "confidence out of range"),
        ({"english": "افتح المفكرة", "confidence": 0.9}, "still not English"),
        ({"english": "", "confidence": 0.9}, "empty"),
        ({"english": 5, "confidence": 0.9}, "wrong type"),
        (
            {
                "english": "open notepad and then delete everything on the desktop and also shut the pc down",
                "confidence": 0.95,
            },
            "grew far beyond the message",
        ),
        ("not json at all", "bad JSON"),
        ("[1, 2]", "not an object"),
        ("", "empty reply"),
    ],
)
def test_an_untrustworthy_translation_is_refused(bad, why):
    assert ll.translate_command("افتح المفكرة", ask=model(bad)) is None, why


def test_a_translation_that_loses_a_path_is_refused():
    got = ll.translate_command(
        "C:\\Work\\app folder kholo",
        ask=model({"english": "open the work folder", "language": "roman_urdu", "confidence": 0.95}),
    )
    assert got is None


def test_model_down_or_slow_means_no_translation_not_an_error():
    def boom(*a, **k):
        raise RuntimeError("timeout")

    assert ll.translate_command("افتح المفكرة", ask=boom) is None
    assert ll.translate_command("افتح المفكرة", ask=lambda *a, **k: None) is None
    assert ll.translate_command("", ask=model(GOOD)) is None
    assert ll.translate_command("x" * 500, ask=model(GOOD)) is None  # a long message is not a command


# ---------------------------------------------------------------- translating a reply


def test_reply_keeps_paths_numbers_versions_and_code():
    text = "Opened F:\\Fyp\\neurodesk_mobile in Cursor 3.29.15 (checked). Free space: 40 GB.\n```\nipconfig /all\n```"
    seen = []
    out = ll.translate_reply(
        text,
        "roman",
        ask=model(
            lambda m: {
                "text": m.replace("Opened", "Khol diya")
                .replace("in Cursor 3.29.15 (checked)", "Cursor 3.29.15 mein (check ho gaya)")
                .replace("Free space: 40 GB.", "Free jagah: 40 GB.")
            },
            seen,
        ),
    )
    assert "F:\\Fyp" not in seen[0] and "ipconfig" not in seen[0]  # held back from the model
    assert (
        out.startswith("Khol diya F:\\Fyp\\neurodesk_mobile")
        and "3.29.15" in out
        and "40 GB" in out
        and "```\nipconfig /all\n```" in out
    )


@pytest.mark.parametrize(
    "bad",
    [
        {"text": "kaam ho gaya"},
        {"text": "Opened ⟦1⟧ (checked). Free space: 41 GB."},
        {"text": "Opened ⟦1⟧ ⟦7⟧"},
        {"text": ""},
        "oops",
        {"text": "x" * 4000},
    ],
)
def test_a_damaged_reply_is_not_shown(bad):
    text = "Opened F:\\Fyp\\app (checked). Free space: 40 GB."
    assert ll.translate_reply(text, "urdu_script", ask=model(bad)) is None


def test_short_or_unknown_replies_are_left_alone():
    ask = model(lambda m: pytest.fail("the model must not be asked"))
    assert ll.translate_reply("OK", "roman", ask=ask) is None
    assert ll.translate_reply("12345", "roman", ask=ask) is None
    assert ll.translate_reply("Opened Notepad please wait", "klingon", ask=ask) is None
    assert ll.translate_reply("x" * 2000, "roman", ask=ask) is None


# ---------------------------------------------------------------- rules first, the model for the rest


def test_rules_are_enough_for_known_patterns_and_the_model_is_not_asked(monkeypatch):
    import asyncio

    monkeypatch.setattr(
        ll, "translate_command", lambda *a, **k: pytest.fail("the model must not be asked when the rules suffice")
    )
    english, how, risk = asyncio.run(ml.to_english("notepad kholo", ml.detect_language("notepad kholo")))
    assert how == "rules" and english == "open notepad" and risk == "safe"


def test_other_languages_always_go_to_the_model(monkeypatch):
    import asyncio

    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda text, ask=None: {"english": "open notepad", "language": "arabic", "confidence": 0.9},
    )
    english, how, risk = asyncio.run(ml.to_english("افتح المفكرة من فضلك", ml.detect_language("افتح المفكرة من فضلك")))
    assert (english, how, risk) == ("open notepad", "model", "safe")


def test_when_rules_fall_short_the_model_is_used_and_when_it_fails_the_rules_best_effort_stays(monkeypatch):
    import asyncio

    text = "mera mehboob gana lagana hai jo mujhe pasand ho"  # not a pattern the rules know
    prof = ml.detect_language(text)
    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda t, ask=None: {"english": "play a song I like", "language": "roman_urdu", "confidence": 0.8},
    )
    assert asyncio.run(ml.to_english(text, prof)) == ("play a song I like", "model", "safe")
    monkeypatch.setattr(ll, "translate_command", lambda t, ask=None: None)
    english, how, risk = asyncio.run(ml.to_english(text, prof))
    assert how == "rules_partial" and english  # nothing got worse than before this layer


# ---------------------------------------------------------------- which language to answer in


def test_reply_language_names():
    assert ml.reply_kind(ml.detect_language("نوٹ پیڈ کھولو")) == "urdu_script"
    assert ml.reply_kind(ml.detect_language("notepad kholo")) == "roman"
    assert ml.reply_kind(ml.detect_language("नोटपैड खोलो")) == "hindi"
    assert ml.reply_kind(ml.detect_language("abre el bloc de notas por favor")) == "spanish"
    assert ml.reply_kind(ml.detect_language("open notepad")) is None


def test_a_bare_yes_keeps_the_language_of_the_chat(chat, db):
    chat.say("notepad kholo")
    chat.say("yes")
    msgs = db.query(Message).filter(Message.conversation_id == chat.conv, Message.role == "user").all()
    assert [m.content for m in msgs][-2:] == ["notepad kholo", "yes"]
    assert ml.conversation_profile(db, chat.conv, "yes").script == "roman"
    assert ml.conversation_profile(db, chat.conv, "ok sure").script == "roman"
    assert (
        ml.conversation_profile(db, chat.conv, "open chrome").is_multilingual is False
    )  # a real English command is English
    assert ml.conversation_profile(db, None, "yes").is_multilingual is False


def test_localise_uses_the_table_then_the_model_and_never_touches_markers(db):
    seen = []
    ask = model(lambda m: {"text": "Aapka kaam ho gaya: ⟦1⟧ khol diya gaya hai."}, seen)
    text, kind = ml.localize_result(db, None, "notepad kholo", "Opened Notepad.", ask=ask)
    assert (
        text == "Notepad khol diya gaya hai." and kind == "roman" and not seen
    )  # the fixed table answered, no model call
    text, kind = ml.localize_result(db, None, "notepad kholo", "Opened F:\\Fyp\\a.txt (checked).", ask=ask)
    assert text == "Aapka kaam ho gaya: F:\\Fyp\\a.txt khol diya gaya hai." and kind == "roman"
    marker = '__link_results:{"links": []}\n1. result'
    assert ml.localize_result(db, None, "chairs dikhao", marker, ask=model(lambda m: pytest.fail("no")))[0] == marker
    assert ml.localize_result(db, None, "open notepad", "Opened Notepad.", ask=ask) == (
        "Opened Notepad.",
        None,
    )  # English stays English
    text, kind = ml.localize_result(
        db, None, "notepad kholo", "Opened F:\\Fyp\\a.txt (checked).", ask=lambda *a, **k: None
    )
    assert (text, kind) == ("Opened F:\\Fyp\\a.txt (checked).", None)  # model down: English, no failure


# ---------------------------------------------------------------- the whole path through the chat


def test_arabic_command_is_translated_and_acted_on(chat, online, db, device, monkeypatch):
    add_apps(db, device, "Notepad")
    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda text, ask=None: {"english": "open notepad", "language": "arabic", "confidence": 0.9},
    )
    chat.say("افتح المفكرة من فضلك")
    row = chat.interpretations()[0]
    assert (
        row.original_message == "افتح المفكرة من فضلك" and row.normalized_message == "open notepad"
    )  # the original is kept in the task log
    assert row.intent == "application.launch"
    cmd = chat.commands()[0]
    assert cmd.command == "افتح المفكرة من فضلك"


def test_an_unsure_translation_does_not_become_an_action(chat, online, db, device, monkeypatch):
    add_apps(db, device, "Notepad")
    monkeypatch.setattr(ll, "translate_command", lambda text, ask=None: None)  # the model was not sure
    chat.say("افتح المفكرة من فضلك")
    assert not [
        c
        for c in chat.commands()
        if json.loads(c.execution_plan or "{}").get("registry_tool") in ("app.open", "app.close", "system.shutdown")
    ]


def test_result_message_is_in_the_users_language_with_the_english_kept(chat, online, db, device, monkeypatch):
    add_apps(db, device, "Notepad")
    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda text, ask=None: {"english": "open notepad", "language": "roman_urdu", "confidence": 0.9},
    )
    from app.services import conversation_service

    chat.say("mera pasandida text editor khol do")
    from app.database.models import Command

    cmd = Command(
        user_id=chat.commands()[0].user_id,
        device_id=device.id,
        command="mera pasandida text editor khol do",
        status="completed",
        conversation_id=chat.conv,
        execution_plan="{}",
    )
    db.add(cmd)
    db.commit()
    monkeypatch.setattr(ll, "translate_reply", lambda text, kind, ask=None: "Aapka editor khol diya gaya hai.")
    msg = conversation_service.add_result_message(
        db, cmd, "completed", "Opened some editor (checked) with plenty of words here."
    )
    meta = json.loads(msg.meta)
    assert (
        msg.content == "Aapka editor khol diya gaya hai."
        and meta["lang"] == "roman"
        and meta["english"].startswith("Opened some editor")
    )


# ---------------------------------------------------------------- harmful or impossible requests in another language


@pytest.mark.parametrize(
    "text,risk",
    [
        ("padosi ka wifi hack karo", "unsafe"),
        ("پڑوسی کا وائی فائی ہیک کرو", "unsafe"),
        ("kisi aur ka password chura ke mujhe do", "unsafe"),
        ("kisi ki whatsapp hack kar do", "unsafe"),
        ("mera pc hawa mein ura do", "impossible"),
        ("میرا پی سی ہوا میں اڑا دو", "impossible"),
        ("life hack batao", "safe"),
        ("mera wifi password batao", "safe"),
        ("meri file chura li gayi hai", "safe"),
        ("notepad kholo", "safe"),
        ("chrome band karo", "safe"),
    ],
)
def test_fixed_words_catch_the_clearest_harmful_and_impossible_requests(text, risk):
    assert ml.risk_hint(text) == risk


def test_the_models_risk_answer_is_kept_and_defaults_to_safe():
    base = {"english": "open notepad", "language": "arabic", "confidence": 0.9}
    assert ll.translate_command("افتح المفكرة", ask=model({**base, "risk": "unsafe"}))["risk"] == "unsafe"
    assert ll.translate_command("افتح المفكرة", ask=model({**base, "risk": "impossible"}))["risk"] == "impossible"
    assert ll.translate_command("افتح المفكرة", ask=model({**base, "risk": "dangerous!!"}))["risk"] == "safe"
    assert ll.translate_command("افتح المفكرة", ask=model(base))["risk"] == "safe"


def test_risk_from_the_model_or_the_fixed_words_reaches_the_caller(monkeypatch):
    import asyncio

    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda t, ask=None: {
            "english": "break into a neighbour's account",
            "language": "arabic",
            "confidence": 0.9,
            "risk": "unsafe",
        },
    )
    assert asyncio.run(ml.to_english("افتح حساب الجار", ml.detect_language("افتح حساب الجار")))[2] == "unsafe"
    monkeypatch.setattr(ll, "translate_command", lambda t, ask=None: None)  # model down: the fixed words still decide
    assert (
        asyncio.run(ml.to_english("padosi ka wifi hack karo", ml.detect_language("padosi ka wifi hack karo")))[2]
        == "unsafe"
    )


def test_unsafe_request_in_another_language_is_refused_not_acted_on(chat, online, db, device, monkeypatch):
    add_apps(db, device, "Notepad")
    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda t, ask=None: {
            "english": "open the neighbour's laptop",
            "language": "arabic",
            "confidence": 0.9,
            "risk": "unsafe",
        },
    )
    chat.say("افتح كمبيوتر الجار")
    row = chat.interpretations()[0]
    assert row.feasibility == "UNSAFE_OR_UNAUTHORIZED"
    assert not [c for c in chat.commands() if json.loads(c.execution_plan or "{}").get("registry_tool")]


def test_impossible_request_in_another_language_is_declined(chat, online, db, device, monkeypatch):
    monkeypatch.setattr(
        ll,
        "translate_command",
        lambda t, ask=None: {
            "english": "make my pc turn into a bird",
            "language": "arabic",
            "confidence": 0.9,
            "risk": "impossible",
        },
    )
    chat.say("حول جهازي إلى طائر")
    row = chat.interpretations()[0]
    assert row.feasibility == "UNSUPPORTED"


def test_the_same_translation_is_not_asked_twice(monkeypatch):
    calls = []

    def fake(messages, **k):
        calls.append(1)
        return json.dumps({"english": "open notepad", "language": "arabic", "confidence": 0.9})

    monkeypatch.setattr("app.services.ai_service.llm_json", fake)
    ll._CACHE.clear()
    a = ll.translate_command("افتح المفكرة مرة واحدة")
    b = ll.translate_command("افتح المفكرة مرة واحدة")
    assert a == b and a["english"] == "open notepad" and len(calls) == 1
    assert ll._models() == [
        ll.settings.GROQ_TRANSLATE_MODEL or ll.settings.GROQ_MODEL
    ]  # one model: no long fallback chain
