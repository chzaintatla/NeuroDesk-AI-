# PyInstaller spec for NeuroDeskAgent.exe (agent API :8002 + session worker :8003).
# Build:  .venv\Scripts\python.exe -m PyInstaller --noconfirm NeuroDeskAgent.spec
# Output: dist\NeuroDeskAgent\NeuroDeskAgent.exe  (picked up by installer\neurodesk.iss)
from PyInstaller.utils.hooks import collect_submodules

hiddenimports = collect_submodules("uvicorn") + collect_submodules("agent") + collect_submodules("aiortc") + collect_submodules("aioice") + collect_submodules("websockets")

a = Analysis(
    ["run_installed_agent.py"],
    pathex=["."],
    hiddenimports=hiddenimports,
    excludes=["tkinter", "matplotlib", "numpy", "PIL.ImageQt"],
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="NeuroDeskAgent",
    console=False,  # runs silently in the background; logs go to %LOCALAPPDATA%\NeuroDesk\logs
    icon="../neurodesk_desktop/windows/runner/resources/app_icon.ico",
)
coll = COLLECT(exe, a.binaries, a.datas, name="NeuroDeskAgent")
