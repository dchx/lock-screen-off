# Lock our Windows screen OFF!

What we want (on Windows 11):

1. While the system is unlocked, the display never turns off.
2. One minute after the system is locked, the display turns off (the delay is configurable).

Windows settings cannot express this. All they offer is either "never turn off the display" or "turn it off after x minutes of inactivity", and that inactivity timer does not care whether the system is locked. That is why this script exists.

## Requirements

- Windows 11.
- Administrator rights. The installer changes the audit policy, the power settings and scheduled tasks.
- PowerShell. The built-in Windows PowerShell is enough. Nothing has to stay open afterwards: there is no background process, only two event-triggered tasks.

## Installation

On Windows 11:

1. Right-click the Start button and open Terminal as administrator.
2. Switch the terminal shell to Windows PowerShell.
3. Run:

```powershell
Set-ExecutionPolicy -Scope Process Bypass  # only needed if you hit a permission error
cd ".../lock-screen-off"                     # cd into the script directory
.\lockoff_start.ps1                          # default: turn the display off after 60 seconds
.\lockoff_start.ps1 -DelaySeconds 120        # optional: turn it off after 120 seconds
```

`-DelaySeconds` accepts an integer from 1 to 3600 seconds; omit it to keep the 60-second default. Running the installer again is safe: the tasks are recreated with `/F`, so a second run simply replaces the old configuration.

## Uninstallation

On Windows 11:

1. Right-click the Start button and open Terminal as administrator.
2. Switch the terminal shell to Windows PowerShell.
3. Run:

```powershell
Set-ExecutionPolicy -Scope Process Bypass  # only needed if you hit a permission error
cd ".../lock-screen-off"                     # cd into the script directory
.\lockoff_end.ps1
```

This deletes the two scheduled tasks and the working directory. It deliberately leaves two system settings alone, so restore them by hand if you want the old behaviour back:

```powershell
# let Windows turn the display off again (example: 10 min on AC, 5 min on battery)
powercfg.exe /change monitor-timeout-ac 10
powercfg.exe /change monitor-timeout-dc 5

# stop writing 4800/4801 records to the Security log
auditpol.exe /set "/subcategory:{0CCE921C-69AE-11D9-BED3-505054503030}" /success:disable
```

## How it works

Four pieces, none of which keeps a process running:

1. **Audit policy.** The installer enables success auditing for the *Other Logon/Logoff Events* subcategory (`{0CCE921C-69AE-11D9-BED3-505054503030}`), so Windows records event **4800** (workstation locked) and **4801** (workstation unlocked) in the Security log.
2. **Two event-triggered tasks.** Both are registered for the current user and run in that user's interactive session (`/IT`), which is what lets them reach the desktop's display:

   | Task | Trigger | Runs |
   | --- | --- | --- |
   | `LockScreenDisplay-Off` | Security event 4800 | `OnLock.vbs` |
   | `LockScreenDisplay-Cancel` | Security event 4801 | `OnUnlock.vbs` |

3. **Power settings.** `monitor-timeout-ac` and `monitor-timeout-dc` are set to `0` (never), so Windows itself no longer turns the display off while you are working.
4. **The payload.** On 4800, `OnLock.ps1` writes a random token to `pending.txt`, sleeps `$DelaySeconds` seconds (60 by default), then turns the display off only if the token in that file is still its own **and** the lock screen (`LogonUI.exe`) is still present. The second check guards against a missed 4801 unlock event or a startup race: an already unlocked session must never power off the display. On 4801, `OnUnlock.ps1` deletes the file, which invalidates any countdown in progress. Turning the display off is a single broadcast of `WM_SYSCOMMAND` / `SC_MONITORPOWER` with `lParam = 2`.

Everything is generated at install time into `%LOCALAPPDATA%\LockScreenDisplay`:

| File | Role |
| --- | --- |
| `OnLock.ps1` | countdown of `$DelaySeconds` seconds (default 60), token check, lock-state check, display off |
| `OnUnlock.ps1` | deletes the marker file, cancelling the countdown |
| `OnLock.vbs`, `OnUnlock.vbs` | silent launchers used as the task actions |
| `pending.txt` | marker; exists only while a countdown is pending |

### Why a VBS launcher instead of calling PowerShell directly

`powershell.exe` is a console application, so Windows creates a console window for it before any script runs. `-WindowStyle Hidden` only hides that window after it exists, which is exactly the black window that flashes on every lock and unlock. `wscript.exe` is a GUI application and can start a process with window state `0`, so the console is never created in the first place.

## Changing the delay

Pass `-DelaySeconds <n>` at install time, in seconds (allowed range: 1–3600). If omitted, the default is 60:

```powershell
.\lockoff_start.ps1 -DelaySeconds 120
```

The value is baked into the generated `OnLock.ps1` when the installer runs. Re-run the installer to change it: the copies under `%LOCALAPPDATA%` are regenerated on every run, so editing them directly has no lasting effect.

## Notes and limitations

- The countdown starts when the workstation is locked. Unlocking inside the configured window cancels it, and locking again starts a fresh countdown.
- The tasks belong to the account that ran the installer and only fire while that account is logged on. Other users on the same machine are unaffected.
- `SC_MONITORPOWER` is a request to the display driver. Internal panels and most external monitors honour it, but some displays only enter standby or ignore it.
- Enabling that audit subcategory adds 4800/4801 records to the Security log, which is a small but non-zero amount of noise.
- On machines where audit policy is pushed by domain GPO, the local setting can be overwritten. Check `auditpol` before blaming the script.

## Troubleshooting

- **The display never turns off after locking.** Verify the two tasks exist with `schtasks /query /tn "LockScreenDisplay-Off"`, confirm the audit policy reads *Success* with `auditpol /get "/subcategory:{0CCE921C-69AE-11D9-BED3-505054503030}"`, and check that locking actually writes a 4800 event to Event Viewer → Windows Logs → Security. If the event is missing, the audit policy is not in effect.
- **A console window still flashes.** The task action must start with `wscript.exe`, not `powershell.exe`. Delete both tasks and run the installer again.
- **`auditpol` fails with 0x00000057 "The parameter is incorrect".** The `{GUID}` was passed unquoted, and PowerShell turned it into a script block, so the argument arrived mangled. Keep the surrounding quotes.
