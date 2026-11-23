"""PowerShell for the Windows Settings actions: each page both opens Settings and reports what is there (Wi-Fi networks,
paired Bluetooth devices, screen resolution and brightness, sound devices and volume, power plan and battery, storage per drive,
notifications, updates). Every script is fixed text: the only value that ever reaches one is a number checked by the caller."""


# Brightness: Get-CimInstance returns objects without callable methods, so WmiSetBrightness has to go through
# Invoke-CimMethod (calling it as $m.WmiSetBrightness(...) always threw, which looked like "this screen can't change").
# The new value is read back, so the answer says what the screen is at now, not only that a command was sent.
def brightness_script(level: int) -> str:
    return (
        "$ErrorActionPreference = 'Stop'; "
        "try { "
        "$m = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods | Select-Object -First 1; "
        "if (-not $m) { throw 'no panel' }; "
        f"Invoke-CimMethod -InputObject $m -MethodName WmiSetBrightness -Arguments @{{ Timeout = [uint32]1; Brightness = [byte]{level} }} | Out-Null; "
        "Start-Sleep -Milliseconds 700; "
        "$now = (Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness | Select-Object -First 1).CurrentBrightness; "
        f'if ([math]::Abs([int]$now - {level}) -le 2) {{ "Brightness is now $now% (you asked for {level}%)." }} '
        f'else {{ "Asked for {level}% but the screen reports $now%." }} '
        "} catch { throw \"Windows can't change this screen's brightness from here (desktop monitors and some external screens "
        'only have buttons on the monitor itself). Details: $($_.Exception.Message)" }'
    )


_READ_BRIGHTNESS = (
    "try { $b = (Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1).CurrentBrightness; "
    "\"Brightness: $b%\" } catch { 'Brightness: not adjustable from Windows on this screen' }"
)

_WIFI = r"""
$cur=''; $sig=''; $rate=''; $auth='';
netsh wlan show interfaces | ForEach-Object {
  if ($_ -match '^\s+SSID\s+:\s(.+)$') { $cur=$Matches[1].Trim() }
  if ($_ -match '^\s+Signal\s+:\s(.+)$') { $sig=$Matches[1].Trim() }
  if ($_ -match '^\s+Receive rate.*:\s(.+)$') { $rate=$Matches[1].Trim() + ' Mbps' }
  if ($_ -match '^\s+Authentication\s+:\s(.+)$') { $auth=$Matches[1].Trim() }
}
if ($cur) { "Connected to: $cur (signal $sig, $rate, $auth)" } else { 'Not connected to any Wi-Fi network' }
$nets=@(); $n=$null;
netsh wlan show networks mode=bssid | ForEach-Object {
  if ($_ -match '^SSID \d+ : (.*)$') { $n=[pscustomobject]@{name=$Matches[1].Trim(); sig=''; auth=''}; $nets+=$n }
  elseif ($n -and $_ -match '^\s+Authentication\s+:\s(.+)$' -and -not $n.auth) { $n.auth=$Matches[1].Trim() }
  elseif ($n -and $_ -match '^\s+Signal\s+:\s(.+)$' -and -not $n.sig) { $n.sig=$Matches[1].Trim() }
}
if ($nets.Count) { ''; "Available networks ($($nets.Count)):"; $nets | Sort-Object { [int]($_.sig -replace '\D','0') } -Descending | ForEach-Object { $nm = if ($_.name) { $_.name } else { '(hidden network)' }; "- $nm - signal $($_.sig) - $($_.auth)" } }
else { 'No other networks found (is Wi-Fi switched on?)' }
$saved = (netsh wlan show profiles | Select-String 'All User Profile' | ForEach-Object { ($_ -split ':',2)[1].Trim() })
if ($saved) { ''; 'Saved networks: ' + ($saved -join ', ') }
"""

_NETWORK = r"""
Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | ForEach-Object {
  $ip = (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress
  "- $($_.Name) ($($_.InterfaceDescription)) - $($_.LinkSpeed) - IP $ip"
}
$gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop
if ($gw) { "Gateway: $gw" }
$dns = (Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses } | Select-Object -First 1).ServerAddresses
if ($dns) { 'DNS: ' + ($dns -join ', ') }
$down = Get-NetAdapter | Where-Object { $_.Status -ne 'Up' } | ForEach-Object { $_.Name }
if ($down) { 'Not connected: ' + ($down -join ', ') }
"""

_BLUETOOTH = r"""
$radio = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'Radio|Adapter|Wireless Bluetooth|Intel|Realtek|Qualcomm|MediaTek' -and $_.FriendlyName -notmatch 'Enumerator|RFCOMM|Generic|Service|Gatt|Protocol' } | Select-Object -First 1
if ($radio) { "Bluetooth adapter: $($radio.FriendlyName) - $($radio.Status)" } else { 'Bluetooth adapter: none found' }
$devs = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -and $_.FriendlyName -notmatch 'Enumerator|RFCOMM|Generic|Service|Gatt|Protocol|Radio|Adapter|Wireless Bluetooth' -and $_.InstanceId -match 'DEV_' }
if ($devs) { ''; 'Paired devices:'; $devs | Sort-Object FriendlyName -Unique | ForEach-Object { $s = if ($_.Status -eq 'OK') { 'paired' } else { $_.Status }; "- $($_.FriendlyName) - $s" } }
else { 'No paired Bluetooth devices found.' }
"""

_DISPLAY = r"""
Get-CimInstance Win32_VideoController | ForEach-Object {
  "Graphics: $($_.Name)"
  if ($_.CurrentHorizontalResolution) { "Resolution: $($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution) at $($_.CurrentRefreshRate) Hz" }
}
$dpi = (Get-ItemProperty 'HKCU:\Control Panel\Desktop\WindowMetrics' -ErrorAction SilentlyContinue).AppliedDPI
if ($dpi) { "Scale: $([math]::Round($dpi / 96 * 100))%" }
$mons = @(Get-CimInstance Win32_DesktopMonitor -ErrorAction SilentlyContinue)
"Screens: $($mons.Count)"
$th = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).AppsUseLightTheme
"Mode: " + $(if ($th -eq 0) { 'dark' } else { 'light' })
"""

_SOUND_CS = r"""
using System; using System.Runtime.InteropServices;
[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume { int a(); int b(); int c(); int d(); int e(); int f(); int GetMasterVolumeLevelScalar(out float l); int g(); int h(); int i(); int j(); int k(); int GetMute(out bool m); }
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice { int Activate(ref Guid id, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator { int n(); int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice d); }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorComObject { }
public static class NdAudio {
  public static string Read() {
    var en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject()); IMMDevice dev; en.GetDefaultAudioEndpoint(0, 1, out dev);
    Guid iid = typeof(IAudioEndpointVolume).GUID; object o; dev.Activate(ref iid, 23, IntPtr.Zero, out o);
    var v = (IAudioEndpointVolume)o; float lvl; bool mute; v.GetMasterVolumeLevelScalar(out lvl); v.GetMute(out mute);
    return Math.Round(lvl * 100) + "|" + (mute ? "muted" : "not muted");
  }
}
"""

_SOUND = (
    "try { Add-Type -TypeDefinition @'\n"
    + _SOUND_CS
    + "\n'@ -ErrorAction Stop; $r = [NdAudio]::Read() -split '\\|'; \"Volume: $($r[0])% ($($r[1]))\" } "
    "catch { 'Volume: could not be read on this PC' }\n"
    'Get-CimInstance Win32_SoundDevice | ForEach-Object { "- $($_.Name) - $($_.Status)" }\n'
)

_POWER = r"""
$plan = (powercfg /getactivescheme) -replace '^.*:\s*[0-9a-f-]+\s*',''
"Power plan: $plan"
$b = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
if ($b) {
  $state = switch ($b.BatteryStatus) { 1 {'on battery'} 2 {'plugged in'} 3 {'fully charged'} 4 {'low'} 5 {'critical'} 6 {'charging'} default {'unknown'} }
  "Battery: $($b.EstimatedChargeRemaining)% ($state)"
  if ($b.EstimatedRunTime -and $b.EstimatedRunTime -lt 71582788) { "Time left: about $([math]::Floor($b.EstimatedRunTime / 60)) h $($b.EstimatedRunTime % 60) min" }
} else { 'Battery: none (a desktop PC)' }
$s = powercfg /query SCHEME_CURRENT SUB_VIDEO VIDEOIDLE 2>$null | Select-String 'Current AC Power Setting Index' | Select-Object -First 1
if ($s) { $sec = [Convert]::ToInt32(($s -replace '.*:\s*0x',''), 16); "Screen turns off after (plugged in): $([math]::Round($sec / 60)) min" }
"""

_NOTIFICATIONS = r"""
$p = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' -ErrorAction SilentlyContinue
"Notifications: " + $(if ($p -and $p.ToastEnabled -eq 0) { 'off' } else { 'on' })
$l = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings' -ErrorAction SilentlyContinue)
$apps = @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings' -ErrorAction SilentlyContinue)
$off = @($apps | Where-Object { (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).Enabled -eq 0 })
"Apps that can notify: $($apps.Count) ($($off.Count) switched off)"
if ($off.Count) { 'Switched off: ' + (($off | Select-Object -First 8 | ForEach-Object { $_.PSChildName.Split('!')[-1].Split('_')[0] }) -join ', ') }
"""

_STORAGE = r"""
Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
  $tot = [math]::Round($_.Size / 1GB, 1); $free = [math]::Round($_.FreeSpace / 1GB, 1); $used = [math]::Round($tot - $free, 1)
  $pct = if ($tot) { [math]::Round($used / $tot * 100) } else { 0 }
  "- $($_.DeviceID) $($_.VolumeName): $used GB used of $tot GB ($pct%), $free GB free"
}
$ss = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' -ErrorAction SilentlyContinue).'01'
"Storage Sense: " + $(if ($ss -eq 1) { 'on' } else { 'off' })
$tmp = (Get-ChildItem $env:TEMP -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
if ($tmp) { "Temporary files: about $([math]::Round($tmp / 1MB)) MB" }
"""

_UPDATE = r"""
$os = Get-CimInstance Win32_OperatingSystem
"Windows: $($os.Caption) (build $($os.BuildNumber))"
if ($os.LastBootUpTime) { "Last restart: $(([datetime]$os.LastBootUpTime).ToString('yyyy-MM-dd HH:mm'))" }
$hf = @(Get-CimInstance Win32_QuickFixEngineering -ErrorAction SilentlyContinue | Sort-Object HotFixID -Descending | Select-Object -First 5)
if ($hf.Count) { ''; 'Latest installed updates:'; $hf | ForEach-Object { "- $($_.HotFixID) - $($_.Description)" + $(if ($_.InstalledOn) { " - $($_.InstalledOn)" }) } }
"""

# page name -> the script whose output the phone shows
SETTINGS_INFO = {
    "wifi": _WIFI,
    "network": _NETWORK,
    "bluetooth": _BLUETOOTH,
    "display": _DISPLAY + _READ_BRIGHTNESS,
    "sound": _SOUND,
    "power": _POWER,
    "notifications": _NOTIFICATIONS,
    "storage": _STORAGE,
    "windows update": _UPDATE,
}
