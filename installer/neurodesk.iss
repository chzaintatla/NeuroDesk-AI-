; NeuroDesk Ai — one-click Windows installer (Inno Setup 6).
; Don't compile this directly; run installer\build_installer.ps1, which builds
; the desktop app and agent first and then calls ISCC on this file.
;
; Installs:
;   {app}\neurodesk_desktop.exe        Flutter desktop app
;   {app}\agent\NeuroDeskAgent.exe     Python agent (API :8002 + GUI session worker :8003)
; and starts the agent at every Windows logon, in the user's own session.

#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif
#define MyAppName "NeuroDesk Ai"
#define MyAppExeName "neurodesk_desktop.exe"
#define AgentExeName "NeuroDeskAgent.exe"

[Setup]
; Keep AppId fixed forever — it's how upgrades find the existing install.
AppId={{2E5D6CEC-CC99-441E-B66C-B2F69A7D10E8}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Sparkwave Digital Systems
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=output
OutputBaseFilename=NeuroDeskSetup-{#MyAppVersion}
SetupIconFile=..\neurodesk_desktop\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"
Name: "autostart"; Description: "Also open the NeuroDesk app (minimized) when Windows starts"; GroupDescription: "Startup:"

[Files]
Source: "..\neurodesk_desktop\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\neurodesk_agent\dist\NeuroDeskAgent\*"; DestDir: "{app}\agent"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\neurodesk_browser_extension\*"; DestDir: "{app}\browser_extension"; Flags: ignoreversion recursesubdirs createallsubdirs

[Registry]
; HKLM Run = starts for every user at logon, inside that user's session (not as a
; Session 0 service), so opening apps / files / the Desktop works as expected.
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "NeuroDeskAgent"; ValueData: """{app}\agent\{#AgentExeName}"" --autostart"; Flags: uninsdeletevalue
; (always: the phone's tasks need the agent, so it is not tied to the optional "autostart" task)
; The desktop app holds the connection to the NeuroDesk server and runs the phone's tasks, so it must start
; too: minimized and without taking focus (--background). Both respect the "Start with Windows" switch.
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "NeuroDeskApp"; ValueData: """{app}\{#MyAppExeName}"" --autostart --background"; Flags: uninsdeletevalue; Tasks: autostart

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
; runasoriginaluser: start as the signed-in user, not with the installer's admin rights.
; The agent starts right after installing, every time (also on silent installs and upgrades).
Filename: "{app}\agent\{#AgentExeName}"; Flags: nowait runasoriginaluser
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM {#AgentExeName}"; Flags: runhidden; RunOnceId: "StopAgent"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM {#MyAppExeName}"; Flags: runhidden; RunOnceId: "StopApp"

[Code]
// Upgrades: stop the running app and agent first so their files can be replaced.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM {#AgentExeName}', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM {#MyAppExeName}', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Result := '';
end;
