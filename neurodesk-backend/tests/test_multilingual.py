"""Tests for Phase 14 multilingual understanding & response localization."""

import pytest
from app.understanding import multilingual
from app.understanding.multilingual import LanguageProfile, detect_language, normalize_to_english, localize_reply


def test_detect_urdu_script():
    cases = [
        "نوٹ پیڈ کھولو",
        "کروم بند کرو",
        "یوٹیوب پر لوفائی میوزک چلاو",
        "اسکرین شاٹ لیں",
        "کمپیوٹر بند کرو",
    ]
    for text in cases:
        prof = detect_language(text)
        assert prof.language == "urdu", f"Failed for {text}"
        assert prof.script in ("urdu", "mixed"), f"Wrong script for {text}: {prof.script}"
        assert prof.is_multilingual is True


def test_detect_roman_urdu():
    cases = [
        "notepad kholo",
        "chrome band karo",
        "youtube pe lofi chalao",
        "screenshot lo",
        "pc shut down karo",
        "downloads folder dikhao",
        "volume mute karo",
        "anydesk install kar do",
        "gana chalao",
        "computer restart karo",
    ]
    for text in cases:
        prof = detect_language(text)
        assert prof.language == "urdu", f"Failed for {text}"
        assert prof.script == "roman", f"Wrong script for {text}: {prof.script}"
        assert prof.is_multilingual is True


def test_detect_english():
    cases = [
        "open notepad",
        "close Google Chrome",
        "take a screenshot of the active window",
        "list files in downloads",
        "turn off the computer",
    ]
    for text in cases:
        prof = detect_language(text)
        assert prof.language == "english", f"Wrong lang for {text}: {prof.language}"
        assert prof.script == "latin"
        assert prof.is_multilingual is False


def test_normalize_roman_urdu_commands():
    cases = [
        ("notepad kholo", "open notepad"),
        ("chrome band karo", "close chrome"),
        ("youtube pe lofi chalao", "play lofi on youtube"),
        ("screenshot lo", "take a screenshot"),
        ("pc shut down karo", "shut down computer"),
        ("anydesk install karo", "install anydesk"),
        ("computer restart karo", "restart computer"),
    ]
    for inp, expected in cases:
        norm = normalize_to_english(inp)
        assert norm.lower() == expected.lower(), f"Expected '{expected}', got '{norm}' for '{inp}'"


def test_normalize_urdu_script_commands():
    cases = [
        ("نوٹ پیڈ کھولو", "open notepad"),
        ("کروم بند کرو", "close chrome"),
        ("اسکرین شاٹ لو", "take screenshot"),
        ("کمپیوٹر بند کرو", "shut down computer"),
        ("کیلکولیٹر کھولو", "open calculator"),
    ]
    for inp, expected in cases:
        norm = normalize_to_english(inp)
        assert expected.lower() in norm.lower(), f"Expected '{expected}' in '{norm}' for '{inp}'"


def test_localize_reply_roman_urdu():
    prof = LanguageProfile(language="urdu", script="roman", confidence=0.9, is_multilingual=True)
    assert localize_reply("Opened Notepad.", prof) == "Notepad khol diya gaya hai."
    assert localize_reply("Screenshot captured.", prof) == "Screenshot le liya gaya hai."
    assert localize_reply("Audio muted.", prof) == "Awaaz mute kar di gayi hai."
    assert localize_reply("Computer locked.", prof) == "Computer lock kar diya gaya hai."


def test_localize_reply_urdu_script():
    prof = LanguageProfile(language="urdu", script="urdu", confidence=0.9, is_multilingual=True)
    assert localize_reply("Opened Notepad.", prof) == "نوٹ پیڈ کھول دیا گیا ہے۔"
    assert localize_reply("Screenshot captured.", prof) == "اسکرین شاٹ لے لیا گیا ہے۔"
    assert localize_reply("Audio muted.", prof) == "آواز بند (میوٹ) کر دی گئی ہے۔"


def test_paths_and_urls_preserved():
    inp = r"F:\Fyp\neurodesk_mobile mein folder kholo"
    norm = normalize_to_english(inp)
    assert r"F:\Fyp\neurodesk_mobile" in norm

    url_inp = "https://github.com/neurodesk chrome mein kholo"
    norm_url = normalize_to_english(url_inp)
    assert "https://github.com/neurodesk" in norm_url


import pytest as _pytest

_ROMAN_SOFTWARE = [
    ("mujhe vlc install kar do", "install vlc"),
    ("mere pc mein 7zip install karo", "install 7zip"),
    ("zoom install karna hai", "install zoom"),
    ("vlc install kar dein please", "install vlc"),
    ("vlc aur 7zip install karo", "install vlc and 7zip"),
    ("python install kardo aur phir vscode install kardo", "install python and vscode"),
    ("vlc hata do", "uninstall vlc"),
    ("whatsapp uninstall karo", "uninstall whatsapp"),
    ("mujhe git chahiye", "install git"),
    ("whatsapp lagao", "install whatsapp"),
    ("mere liye calculator kholo", "open calculator"),
    ("zara notepad khol do", "open notepad"),
    ("mujhe notepad kholna hai", "open notepad"),
    ("ipconfig chalao", "run ipconfig"),
    ("python ka version batao", "check my python version"),
]


@_pytest.mark.parametrize("said,english", _ROMAN_SOFTWARE)
def test_roman_urdu_software_and_open_requests(said, english):
    assert normalize_to_english(said) == english


def test_plain_english_with_me_is_not_roman_urdu():
    assert not detect_language("get me Notepad++").is_multilingual
