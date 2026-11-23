"""Windows settings from plain sentences: volume, brightness, dark mode and Settings pages.

These are fixed actions (no AI): a sentence maps to one builder, the value is checked (0-100, on/off, a known page),
and the script is generated from those checked values only."""

import pytest

from app.api import quick_actions as q
from app.services import direct_tools
from app.tools import registry


def _script(text: str) -> str:
    result = direct_tools.direct_plan(text)
    assert result is not None, f"no plan for {text!r}"
    return result[1]["powershell_command"]


def test_set_volume_sentences_map_to_a_volume_plan():
    for text in ("set volume to 40%", "turn the volume to 40", "volume 40", "Set my laptop volume to 40 %"):
        script = _script(text)
        assert "Volume set to about 40%" in script, text
        assert "-lt 20" in script  # 40% = 20 steps of 2% up after going to zero


def test_brightness_sentences_map_to_a_brightness_plan():
    script = _script("set brightness to 70")
    # the CIM object has no callable methods: the change goes through Invoke-CimMethod, and the new value is read back
    assert "Invoke-CimMethod" in script and "WmiSetBrightness" in script and "Brightness = [byte]70" in script
    assert "WmiMonitorBrightness" in script and "you asked for 70%" in _script("brightness 70%")


def test_dark_mode_on_and_off():
    off = _script("turn dark mode off")
    assert "Value 1" in off and "AppsUseLightTheme" in off  # light theme value 1 = dark mode off
    on = _script("enable dark mode")
    assert "Value 0" in on and "Dark mode on" in on


def test_open_settings_pages_use_fixed_addresses():
    assert "ms-settings:network-wifi" in _script("open wifi settings")
    assert "ms-settings:network-wifi" in _script("open wi-fi settings")
    assert "ms-settings:display" in _script("show display settings")
    assert "ms-settings:windowsupdate" in _script("open windows update settings")
    assert "ms-settings:'" in _script("open settings")


@pytest.mark.parametrize("text", ["set volume to 150", "brightness 101", "set brightness to -5"])
def test_out_of_range_values_are_refused_not_run(text):
    # the builder refuses; the request falls through to the AI planner, which cannot run a fixed plan here
    assert direct_tools.direct_plan(text) is None


def test_volume_up_and_down_stay_media_keys():
    # "turn the volume up" is a media key, not a level; it must not be taken by the settings rule
    assert direct_tools._settings_plan("turn the volume up") is None


def test_unknown_settings_page_is_refused():
    assert direct_tools._settings_plan("open printer settings") is None
    with pytest.raises(ValueError):
        q._open_settings({"page": "../../evil"})


def test_level_must_be_a_whole_number():
    with pytest.raises(ValueError):
        q._level({"level": "40; Remove-Item C:\\"})
    assert q._level({"level": "40%"}) == 40


def test_registry_exposes_settings_tools():
    for name in ("system.set_volume", "system.set_brightness", "system.dark_mode", "system.open_settings"):
        assert name in registry.REGISTRY, name
        assert registry.REGISTRY[name].risk == "safe"


@pytest.mark.parametrize(
    "page,marker",
    [
        ("wifi", "netsh wlan show networks"),
        ("bluetooth", "Get-PnpDevice -Class Bluetooth"),
        ("display", "Resolution:"),
        ("sound", "Volume:"),
        ("power", "powercfg"),
        ("storage", "Win32_LogicalDisk"),
        ("notifications", "ToastEnabled"),
        ("network", "Get-NetAdapter"),
        ("windows update", "Win32_QuickFixEngineering"),
    ],
)
def test_each_settings_page_opens_and_reports_its_data(page, marker):
    label, plan = q._open_settings({"page": page})
    script = plan["powershell_command"]
    assert (
        script.startswith("Start-Process 'ms-settings:") and marker in script
    )  # opens the page AND reads what is on it
    assert "\n" in script


def test_settings_page_names_are_still_a_fixed_list():
    with pytest.raises(ValueError):
        q._open_settings({"page": "wifi'; Remove-Item C:\\ -Recurse #"})
