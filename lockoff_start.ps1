#Requires -RunAsAdministrator

param(
    # Seconds to wait after locking before turning the display off; defaults to 60.
    [Parameter()]
    [ValidateRange(1, 3600)]
    [int]$DelaySeconds = 60
)

$ErrorActionPreference = "Stop"

$dir = "$env:LOCALAPPDATA\LockScreenDisplay"
New-Item -ItemType Directory -Path $dir -Force | Out-Null

$lockScript = Join-Path $dir "OnLock.ps1"
$unlockScript = Join-Path $dir "OnUnlock.ps1"
$lockLauncher = Join-Path $dir "OnLock.vbs"
$unlockLauncher = Join-Path $dir "OnUnlock.vbs"
$marker = Join-Path $dir "pending.txt"

# Wait $DelaySeconds after locking; cancel if unlocked during the wait
$lockScriptContent = @'
$ErrorActionPreference = "SilentlyContinue"

$marker = Join-Path $env:LOCALAPPDATA "LockScreenDisplay\pending.txt"
$token = [guid]::NewGuid().ToString()

Set-Content -Path $marker -Value $token -Force
Start-Sleep -Seconds __DELAY__

# The marker cancels a pending countdown, but a missed 4801 unlock event or a
# startup race can leave a stale marker. Before powering the display off, verify
# the session is still locked (LogonUI.exe is present). An already unlocked
# session must never power off the display, regardless of the marker state.
$markerStillValid = (Test-Path $marker) -and ((Get-Content $marker -Raw).Trim() -eq $token)

$stillLocked = $false
for ($i = 0; $i -lt 3; $i++) {
    if (Get-Process -Name LogonUI -ErrorAction SilentlyContinue) {
        $stillLocked = $true
        Start-Sleep -Seconds 1
    } else {
        $stillLocked = $false
        break
    }
}

if ($markerStillValid -and $stillLocked) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public class DisplayControl {
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern IntPtr SendMessage(
        IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam
    );
}
"@

    [DisplayControl]::SendMessage(
        [IntPtr]0xffff,
        0x0112,
        [IntPtr]0xF170,
        [IntPtr]2
    ) | Out-Null
}
'@
$lockScriptContent.Replace('__DELAY__', $DelaySeconds) | Set-Content -Path $lockScript -Encoding UTF8

# On unlock, delete the marker so any pending lock task is invalidated
@'
$marker = Join-Path $env:LOCALAPPDATA "LockScreenDisplay\pending.txt"
Remove-Item $marker -Force -ErrorAction SilentlyContinue
'@ | Set-Content -Path $unlockScript -Encoding UTF8

# Generate a VBS launcher that starts PowerShell with a hidden window.
# powershell.exe is a console app, so -WindowStyle Hidden still creates a
# console window first (a visible flash). wscript.exe is a GUI app and can
# start a process with window state 0, so nothing is ever drawn on screen.
function New-HiddenLauncher {
    param(
        [string]$TargetScript,
        [string]$LauncherPath
    )

    $template = @'
Set sh = CreateObject("WScript.Shell")
sh.Run "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""__SCRIPT__""", 0, False
'@

    $template.Replace('__SCRIPT__', $TargetScript) | Set-Content -Path $LauncherPath -Encoding ASCII
}

New-HiddenLauncher -TargetScript $lockScript   -LauncherPath $lockLauncher
New-HiddenLauncher -TargetScript $unlockScript -LauncherPath $unlockLauncher

# Enable auditing of lock/unlock events.
# The subcategory must be quoted: an unquoted {GUID} is parsed by PowerShell as a
# script block, so auditpol receives a mangled value and fails with 0x57
# "The parameter is incorrect". Quoting keeps the braces in the argument.
$lockAuditSubcategory = '{0CCE921C-69AE-11D9-BED3-505054503030}'

auditpol.exe /set "/subcategory:$lockAuditSubcategory" /success:enable
if ($LASTEXITCODE -ne 0) {
    throw "auditpol failed with exit code ${LASTEXITCODE} - lock/unlock auditing was not enabled, so events 4800/4801 will never fire."
}

# Show the resulting policy so the setting can be verified at a glance
auditpol.exe /get "/subcategory:$lockAuditSubcategory"

# Never turn off the display automatically during normal use
powercfg.exe /change monitor-timeout-ac 0
powercfg.exe /change monitor-timeout-dc 0

# Current user identity
$user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

# Create the task triggered by the lock event
$lockAction = "wscript.exe //B //Nologo `"$lockLauncher`""

schtasks.exe /Create /TN "LockScreenDisplay-Off" `
    /SC ONEVENT /EC Security `
    /MO "*[System[Provider[@Name='Microsoft-Windows-Security-Auditing'] and EventID=4800]]" `
    /TR $lockAction /RU $user /IT /F
if ($LASTEXITCODE -ne 0) {
    throw "Failed to create task 'LockScreenDisplay-Off' (exit code $LASTEXITCODE)."
}

# Create the task triggered by the unlock event
$unlockAction = "wscript.exe //B //Nologo `"$unlockLauncher`""

schtasks.exe /Create /TN "LockScreenDisplay-Cancel" `
    /SC ONEVENT /EC Security `
    /MO "*[System[Provider[@Name='Microsoft-Windows-Security-Auditing'] and EventID=4801]]" `
    /TR $unlockAction /RU $user /IT /F
if ($LASTEXITCODE -ne 0) {
    throw "Failed to create task 'LockScreenDisplay-Cancel' (exit code $LASTEXITCODE)."
}

Write-Host ""
Write-Host "Configuration complete!" -ForegroundColor Green
Write-Host "The display turns off $DelaySeconds seconds after locking; unlocking cancels the pending action."
Write-Host "The display will not turn off automatically during normal use."
