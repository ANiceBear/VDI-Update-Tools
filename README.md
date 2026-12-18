# VDI Update Tools

Updates Citrix Workspace app (native x64), the Microsoft Teams VDI plugin, and the Zoom VDI Universal Plugin on Windows endpoints.

## Quick start

Run in an elevated 64-bit Windows PowerShell 5.1 console. Review the script before running it. Use SYSTEM/RMM in a separate session if you want the optional user sign-out to work.

```powershell
$ref=(Invoke-RestMethod 'https://api.github.com/repos/ANiceBear/VDI-Update-Tools/commits/main').sha; & ([scriptblock]::Create((Invoke-RestMethod "https://raw.githubusercontent.com/ANiceBear/VDI-Update-Tools/$ref/CitrixWorkspaceAndTeamsVDIUpdate.ps1")))
```

The one-liner resolves the latest main commit and runs its script. For controlled deployments, replace the dynamic commit lookup with an explicitly reviewed commit SHA. This runs remote code with the caller's privileges; HTTPS and commit pinning are not substitutes for source review.

## Workflow

- Checks official published versions against installed Workspace, Teams VDI and Zoom VDI; preserves reinstall consent for current or unknown versions and refuses a known downgrade.
- When Workspace maintenance is required or explicitly approved, offers sign-out of a single verified interactive user in another session. Only Y/N are accepted; sign-out defaults to Yes after 30 seconds when cancellable console input is available. Multiple users, an executing-session target, or unavailable input result in skipped sign-out.
- Attempts explicit Workspace removal using the machine's registered Citrix uninstall commands, the verified current installer when available, and detected Workspace MSI product codes via silent Windows Installer uninstall. No Win32_Product scan is used. Machine-scope removal does not guarantee removal of other users' per-user installations.
- Uses the Citrix download page checksum when available, or the exact-version x64 Microsoft WinGet manifest checksum from the official Citrix CDN URL. Validates installer version and Citrix Authenticode signature. If neither checksum source is available, attempts a fresh exact-version official Citrix CDN download and validates version and signature; a local SHA-256 pins the verified bytes for execution. Older Workspace installer media are retained until successful replacement.
- If the latest x64 installer cannot be downloaded or verified, tries earlier generally available current-release versions, no older than the originally installed version. Uses the latest successfully verified candidate; prompts before a same-version recovery/repair. The advertised latest version remains separate from the selected recovery version, so a fallback is not reported as current. An administrator can also stage an exact versioned online x64 installer in the cache (`CitrixWorkspaceApp_x64_<version>.exe`); it must match the independently published hash and valid Citrix signature.
- Explicit removal remains possible even without a verified replacement, but requires Y confirmation if neither the latest nor a recovery installer is available. If preparation failed and removal is approved, retries download and verification after removal. **Even if uninstall fails, attempts `/silent /CleanInstall /InstallMSTeamsPlugin=Y` when a verified native x64 installer is available.**
- Checks reboot indicators before removal, after removal, and after clean installation; distinguishes new indicators from existing Windows reboot flags. Waits briefly for Citrix installer workers to settle, and does not launch a second setup while workers remain active. `/CleanInstall` is still attempted after removal errors when a verified installer is available and no overlapping setup worker remains.
- Reports signed-decimal and hexadecimal installer error codes, prints recently updated Citrix setup log paths and relevant error lines, and retains recovery media after failure. Citrix App Protection can require a user-initiated reboot before Workspace is available. The script does not initiate a reboot or disable App Protection; restart when authorized and verify Workspace before rerunning.
- Updates the Zoom VDI Universal Plugin only when Workspace is registered and any Workspace installation has completed without a detected restart requirement or failure. Uses a unique MSI log for each attempt and verifies installed versions and Citrix integration.

**Important:** If the installer download or verification fails after removal, Workspace can remain uninstalled. Never run an unverified replacement installer. Test on a non-production endpoint before broad deployment. This version has been reviewed statically but has not been executed on a Windows test endpoint.

Installer cache and timestamped Zoom MSI logs are located in `C:\VDIUpdateTools`. Citrix installer logs remain in the vendor's log directories (typically `C:\Program Files (x86)\Citrix\Logs` or `C:\Program Files\Citrix\Logs`).
