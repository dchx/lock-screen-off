schtasks.exe /Delete /TN "LockScreenDisplay-Off" /F
schtasks.exe /Delete /TN "LockScreenDisplay-Cancel" /F

Remove-Item "$env:LOCALAPPDATA\LockScreenDisplay" -Recurse -Force
