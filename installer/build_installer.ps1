<#
Builds the one-click installer: installer\output\NeuroDeskSetup-<version>.exe

  .\installer\build_installer.ps1 -BackendUrl https://your-backend.onrender.com
  .\installer\build_installer.ps1 -BackendUrl https://your-backend.onrender.com -Version 1.0.1

Needs: Flutter, Python 3 (for the agent's .venv), Inno Setup 6
(install once with: winget install --id JRSoftware.InnoSetup -e).
#>
param(
    [Parameter(Mandatory = $true)][string]$BackendUrl,
    [string]$Version = "1.0.0"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$desktop = Join-Path $root "neurodesk_desktop"
$agent = Join-Path $root "neurodesk_agent"

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Check($what) { if ($LASTEXITCODE -ne 0) { throw "$what failed (exit code $LASTEXITCODE)" } }

# 1. Locate Inno Setup first, so we fail fast before the long builds.
$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) {
    throw "Inno Setup 6 not found. Install it with: winget install --id JRSoftware.InnoSetup -e"
}

# 2. Desktop app, pointed at the hosted backend.
Step "Building desktop app (BACKEND_URL=$BackendUrl)"
Push-Location $desktop
try {
    flutter build windows --release "--dart-define=BACKEND_URL=$BackendUrl"; Check "flutter build"
} finally { Pop-Location }

# Flutter apps need the MSVC runtime; bundle it so clean PCs don't need the VC++ redistributable.
$release = Join-Path $desktop "build\windows\x64\runner\Release"
foreach ($dll in "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll") {
    Copy-Item (Join-Path "$env:WINDIR\System32" $dll) $release -Force
}

# 3. Agent -> NeuroDeskAgent.exe (Python is bundled; users don't need it installed).
Step "Building agent executable"
Push-Location $agent
try {
    # Windows PowerShell 5.1 turns native stderr output (pip notices, PyInstaller logs)
    # into terminating errors under 'Stop'; exit codes are checked explicitly instead.
    $ErrorActionPreference = "Continue"
    $py = Join-Path $agent ".venv\Scripts\python.exe"
    if (-not (Test-Path $py)) {
        python -m venv .venv; Check "venv creation"
    }
    & $py -m pip install -q -r requirements.txt pyinstaller; Check "pip install"
    & $py -m PyInstaller --noconfirm NeuroDeskAgent.spec; Check "PyInstaller"
} finally { Pop-Location }

# 4. Installer.
Step "Compiling installer"
Push-Location $PSScriptRoot
try {
    & $iscc "/DMyAppVersion=$Version" neurodesk.iss; Check "Inno Setup"
} finally { Pop-Location }

$out = Join-Path $PSScriptRoot "output\NeuroDeskSetup-$Version.exe"
Write-Host "`nDone: $out" -ForegroundColor Green
