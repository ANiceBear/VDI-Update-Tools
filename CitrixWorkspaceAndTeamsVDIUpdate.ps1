#Requires -Version 5.1
# Run in elevated 64-bit Windows PowerShell on the endpoint (SYSTEM/RMM for signout).
$ErrorActionPreference = 'Stop'

# Optional RMM-hosted source of the latest Citrix-signed x64 installer.
# If blank, try the official Citrix versioned CDN location.
$WorkspaceX64DownloadUrlOverride = ''
$Path = 'C:\VDIUpdateTools\CitrixWorkspaceApp.exe'
$NativeX64Path = 'C:\VDIUpdateTools\CitrixWorkspaceApp_x64.exe'
$ZoomPath = 'C:\VDIUpdateTools\ZoomVDIUniversalPluginx64.msi'

# Official publication pages. Versions are discovered afresh on EVERY execution.
$WorkspaceReleasesUrl = 'https://www.citrix.com/downloads/workspace-app/windows/workspace-app-for-windows-latest.html'
# Citrix also publishes the current release through an alternate official page.
$WorkspaceAlternateReleasesUrl = 'https://www.citrix.com/downloads/workspace-app/windows/workspace-app-for-windows-latest.ext.ext.html'
$TeamsReleasesUrl = 'https://learn.microsoft.com/en-us/microsoftteams/vdi-2'
$ZoomReleasesUrl = 'https://support.zoom.com/hc/en/article?id=zm_kb&sysparm_article=KB0063810'
$WorkspaceLifecycleUrl = 'https://www.citrix.com/fragments/table-fragments/workspace-app-win'

function Convert-PublishedVersion {
    param([Parameter(Mandatory)][string]$Text, [switch]$Teams)
    $v = $Text.Trim()
    # Microsoft calls the plugin 2026.xx.x.x; Add/Remove Programs may display 26.xx.x.x.
    if ($Teams -and $v -match '^20(\d{2})(\.\d+\.\d+\.\d+)$') {
        $v = "$($Matches[1])$($Matches[2])"
    }
    try { return [version]$v } catch { throw "Invalid published version: $Text" }
}

function Get-OfficialHtml {
    param([Parameter(Mandatory)][string]$Uri)
    $params = @{
        Uri = $Uri
        UseBasicParsing = $true
        TimeoutSec = 45
        Headers = @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) PowerShell-CitrixInventory/1.0' }
    }
    # Retry transient availability errors; never silently fall back to static values.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try { return (Invoke-WebRequest @params).Content }
        catch {
            if ($attempt -eq 3) { throw "Official version lookup failed: $Uri. $($_.Exception.Message)" }
            Start-Sleep -Seconds (2 * $attempt)
        }
    }
}

function Convert-HtmlToText {
    param([string]$Html)
    $s = $Html -replace '(?is)<(script|style)\b[^>]*>.*?</\1>', ' '
    $s = $s -replace '(?i)<br\s*/?>', ' '
    $s = $s -replace '(?i)</(?:td|th|p|div|h[1-6])\s*>', ' '
    $s = $s -replace '(?is)<[^>]+>', ' '
    $s = [System.Net.WebUtility]::HtmlDecode($s)
    return ($s -replace '\s+', ' ').Trim()
}

function Get-WorkspacePublishedVersion {
    $releasePageErrors = @()
    $script:WorkspaceReleaseHtml = $null
    $script:WorkspaceVersionSource = 'Unknown'
    $script:WorkspaceKnownReleases = @()
    foreach ($uri in @($WorkspaceReleasesUrl,$WorkspaceAlternateReleasesUrl)) {
        try {
            $html = Get-OfficialHtml -Uri $uri
            $plain = Convert-HtmlToText -Html $html
            # The immediate x64 heading is the online installer, NOT the offline installer.
            $pattern = '(?is)Citrix\s+Workspace[\s™®]*app\s+for\s+Windows\s+(?:CR\s+)?\d{4}(?:\.\d+)?\s+x64\b(?!\s*-\s*Offline)(?:(?!Citrix\s+Workspace[\s™®]*app).){0,1200}?\bVersion\s*:\s*(?<Version>\d+\.\d+\.\d+\.\d+)'
            $match = [regex]::Match($plain,$pattern)
            if ($match.Success) {
                $version = Convert-PublishedVersion -Text $match.Groups['Version'].Value
                $script:WorkspaceReleaseHtml = $html
                $script:WorkspaceVersionSource = 'Citrix downloads'
                if ($uri -eq $WorkspaceAlternateReleasesUrl) {
                    Write-Host '      [DIAG] Official alternate Citrix download page used.' -ForegroundColor Yellow
                }
                return $version
            }
            $releasePageErrors += "No parseable online x64 version at $uri"
        } catch {
            $releasePageErrors += $_.Exception.Message
        }
    }

    # Separate official Citrix current-release lifecycle fragment, not a static
    # fallback version. Never treat an LTSR release as the latest CR.
    try {
        # Future GA dates are not current releases.
        $releases = @(Get-WorkspaceLifecycleRecords | Where-Object { $_.ReleaseDate.Date -le (Get-Date).Date })
        $script:WorkspaceKnownReleases = $releases
        if ($releases.Count -gt 0) {
            $latest = $releases | Sort-Object -Property Version -Descending | Select-Object -First 1
            $script:WorkspaceVersionSource = 'Citrix lifecycle'
            Write-Host "      [DIAG] Citrix download page lookup unavailable ($($releasePageErrors -join '; ')); official lifecycle table used." -ForegroundColor Yellow
            return $latest.Version
        }
        throw 'Lifecycle table returned no current-release records.'
    } catch {
        throw "Citrix download page lookup failed ($($releasePageErrors -join '; ')); lifecycle lookup failed: $($_.Exception.Message)"
    }
}

function Get-WorkspaceWingetX64Hash {
    param([Parameter(Mandatory)][version]$Version)
    # Microsoft WinGet manifests are an independent checksum source, not a Citrix
    # publication. Require exact package/version/x64/official vendor URL, and
    # separately check Authenticode on the downloaded installer.
    $uri="https://raw.githubusercontent.com/microsoft/winget-pkgs/master/manifests/c/Citrix/Workspace/$Version/Citrix.Workspace.installer.yaml"
    $yaml=Get-OfficialHtml -Uri $uri
    if ($yaml -notmatch '(?m)^PackageIdentifier:[ \t]*Citrix\.Workspace[ \t]*\r?$') {
        throw 'WinGet manifest package identifier did not match Citrix.Workspace.'
    }
    $ver=[regex]::Match($yaml,'(?m)^PackageVersion:[ \t]*(?<Version>\d+\.\d+\.\d+\.\d+)[ \t]*\r?$')
    if (-not $ver.Success -or [version]$ver.Groups['Version'].Value -ne $Version) {
        throw 'WinGet manifest version did not match the Citrix lifecycle build.'
    }
    $sections=[regex]::Matches($yaml,'(?ms)^[ \t]*-[ \t]*Architecture:[ \t]*x64[ \t]*\r?$(?<Block>.*?)(?=^[ \t]*-[ \t]*Architecture:|^\S|\z)')
    if ($sections.Count -ne 1) { throw 'WinGet manifest does not contain exactly one x64 installer.' }
    $block=$sections[0].Groups['Block'].Value
    $urlMatch=[regex]::Match($block,'(?m)^[ \t]+InstallerUrl:[ \t]*(?<Url>https://[^\s]+)[ \t]*\r?$')
    $hashMatch=[regex]::Match($block,'(?m)^[ \t]+InstallerSha256:[ \t]*(?<Hash>[A-Fa-f0-9]{64})[ \t]*\r?$')
    $expected="https://downloadplugins.citrix.com/ReceiverUpdates/Prod/Receiver/Win/CitrixWorkspaceApp_x64_$Version.exe"
    if (-not $urlMatch.Success -or $urlMatch.Groups['Url'].Value -cne $expected -or -not $hashMatch.Success) {
        throw 'WinGet x64 installer URL/checksum did not match the expected Citrix CDN path.'
    }
    return $hashMatch.Groups['Hash'].Value.ToUpperInvariant()
}

function Get-WorkspacePublishedSha256 {
    # Checksum applies ONLY to the online x64 installer. The evergreen x86
    # installer and offline x64 installer have different SHA-256 values.
    $pattern = '(?is)Citrix\s+Workspace[\s™®]*app\s+for\s+Windows\s+(?:CR\s+)?\d{4}(?:\.\d+)?\s+x64\b(?!\s*-\s*Offline)(?:(?!Citrix\s+Workspace[\s™®]*app).){0,1300}?\bVersion\s*:\s*(?<Version>\d+\.\d+\.\d+\.\d+)(?:(?!Citrix\s+Workspace[\s™®]*app).){0,500}?\bSHA-256\s*-\s*(?<Hash>[a-fA-F0-9]{64})'
    # Try the page already used for version discovery, then both official URLs.
    $errors = @()
    if ($script:WorkspaceReleaseHtml) {
        $plain = Convert-HtmlToText -Html $script:WorkspaceReleaseHtml
        $match = [regex]::Match($plain,$pattern)
        if ($match.Success -and [version]$match.Groups['Version'].Value -eq $latestWorkspace) {
            return $match.Groups['Hash'].Value.ToUpperInvariant()
        }
        $errors += 'Cached download page has no matching online x64 checksum.'
    }
    foreach ($uri in @($WorkspaceReleasesUrl,$WorkspaceAlternateReleasesUrl)) {
        try {
            $html = Get-OfficialHtml -Uri $uri
            $plain = Convert-HtmlToText -Html $html
            $match = [regex]::Match($plain,$pattern)
            if ($match.Success -and [version]$match.Groups['Version'].Value -eq $latestWorkspace) {
                $script:WorkspaceReleaseHtml = $html
                return $match.Groups['Hash'].Value.ToUpperInvariant()
            }
            $errors += "No matching online x64 checksum at $uri"
        } catch {
            $errors += $_.Exception.Message
        }
    }
    try {
        $hash=Get-WorkspaceWingetX64Hash -Version $latestWorkspace
        Write-Host "      [DIAG] Citrix page checksum unavailable; exact-version Microsoft WinGet x64 SHA-256 used for $latestWorkspace." -ForegroundColor Yellow
        return $hash
    } catch { $errors += "WinGet: $($_.Exception.Message)" }
    throw "Native x64 SHA-256 for $latestWorkspace could not be verified: $($errors -join '; ')"
}

function Get-TeamsPublishedVersion {
    $html = Get-OfficialHtml -Uri $TeamsReleasesUrl
    # Find Microsoft's release notes table, not other Teams/SlimCore version references.
    $tables = [regex]::Matches($html, '(?is)<table\b[^>]*>.*?</table>')
    foreach ($table in $tables) {
        $plain = Convert-HtmlToText -Html $table.Value
        if ($plain -notmatch '(?i)Release\s+note\s+version' -or $plain -notmatch '(?i)Platform') { continue }
        $windowsVersions = @()
        $rows = [regex]::Matches($table.Value, '(?is)<tr\b[^>]*>(.*?)</tr>')
        foreach ($row in $rows) {
            $cells = [regex]::Matches($row.Groups[1].Value, '(?is)<t[dh]\b[^>]*>(.*?)</t[dh]>')
            if ($cells.Count -lt 2) { continue }
            $platform = Convert-HtmlToText -Html $cells[1].Groups[1].Value
            if ($platform -notmatch '(?i)\bWindows\b') { continue }
            $versionText = Convert-HtmlToText -Html $cells[0].Groups[1].Value
            foreach ($v in [regex]::Matches($versionText, '\b20\d{2}\.\d+\.\d+\.\d+\b')) {
                $windowsVersions += (Convert-PublishedVersion -Text $v.Value -Teams)
            }
        }
        if ($windowsVersions.Count -gt 0) {
            return ($windowsVersions | Sort-Object -Descending | Select-Object -First 1)
        }
    }
    throw "Couldn't identify a Windows Teams VDI Citrix plugin version in Microsoft's release-notes table: $TeamsReleasesUrl"
}

function Get-ZoomPublishedPlugin {
    $html = [System.Net.WebUtility]::HtmlDecode((Get-OfficialHtml -Uri $ZoomReleasesUrl))
    # Zoom's official downloads page links to versioned Windows Universal MSI files.
    $pattern = '(?i)https://(?:zoom\.us/download/vdi/|cdn\.zoom\.us/prod/vdi/)(?<ver>\d+(?:\.\d+){3})/(?:x64/)?ZoomVDIUniversalPluginx64\.msi(?:\?[^"''<>\s\\]*)?'
    $candidates = @(
        foreach ($item in [regex]::Matches($html,$pattern)) {
            [pscustomobject]@{
                Version = [version]$item.Groups['ver'].Value
                Url = ($item.Value -replace '\\+$','')
            }
        }
    )
    if (-not $candidates.Count) { throw "No current Windows x64 Zoom MSI found at $ZoomReleasesUrl" }
    return ($candidates | Sort-Object Version -Descending | Select-Object -First 1)
}

function Get-ZoomStatus {
    param([string]$Installed,[version]$Published)
    if ([string]::IsNullOrWhiteSpace($Installed)) { return 'MISSING' }
    if ($null -eq $Published) { return 'UNKNOWN' }

    # MSI ProductVersion is three-part, for example 7.2.27220, even when
    # Zoom publishes four parts, for example 7.2.10.27220.
    # Trim first: Windows Installer COM can return a leading space.
    $normalized = $Installed.Trim()
    try {
        if ($normalized -match '^(\d+)\.(\d+)\.(\d{4,6})$') {
            $actual = [version]("$($Matches[1]).$($Matches[2]).0.$($Matches[3])")
            $expected = [version]("$($Published.Major).$($Published.Minor).0.$($Published.Revision)")
        } elseif ($normalized -match '^\d+\.\d+\.\d+\.\d+$') {
            $actual = [version]$normalized
            $expected = $Published
        } else { return 'UNCOMPARABLE' }
    } catch { return 'UNCOMPARABLE' }
    if ($actual -lt $expected) { return 'OUTDATED' }
    if ($actual -gt $expected) { return 'NEWER THAN PUBLISHED' }
    return 'CURRENT'
}

function Get-WorkspaceLifecycleRecords {
    # Citrix's current-release lifecycle fragment is sometimes structured as
    # column-wise lists (Build Version/GA Date) rather than one <tr> per build.
    # Handle BOTH documented page layouts and pair columns by row position.
    $html = Get-OfficialHtml -Uri $WorkspaceLifecycleUrl
    $rows = @(
        foreach ($table in [regex]::Matches($html,'(?is)<table\b[^>]*>.*?</table>')) {
            foreach ($row in [regex]::Matches($table.Value,'(?is)<tr\b[^>]*>.*?</tr>')) {
                $cells = @(
                    foreach ($cell in [regex]::Matches($row.Value,'(?is)<t[dh]\b[^>]*>(.*?)</t[dh]>')) {
                        Convert-HtmlToText -Html $cell.Groups[1].Value
                    }
                )
                if ($cells.Count -lt 4 -or $cells[0] -notmatch 'Citrix\s+Workspace\s+app\s+for\s+Windows') { continue }
                if ($cells[2] -notmatch '^\d{2}\.\d{1,2}\.\d+\.\d+$') { continue }
                $dateValue = [datetime]::MinValue
                # Force the string[] overload of DateTime.TryParseExact in Windows PowerShell.
                [string[]]$patterns=@('d-MMM-yy','dd-MMM-yy','d-MMM-yyyy','dd-MMM-yyyy')
                if ([datetime]::TryParseExact($cells[3].Trim(),$patterns,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None,[ref]$dateValue)) {
                    [pscustomobject]@{
                        Version = [version]$cells[2]
                        ReleaseDate = $dateValue
                    }
                }
            }
        }
    )
    if ($rows.Count) { return $rows }

    # Current Citrix fragment also renders Build Version and GA Date as
    # separate ordered columns; align each version with the same-index date.
    $plain = Convert-HtmlToText -Html $html
    $buildBlock = [regex]::Match($plain,'(?is)\bBuild\s+Version\b(?<Values>.*?)\bGA\s+Date\b')
    $dateBlock = [regex]::Match($plain,'(?is)\bGA\s+Date\b(?<Values>.*?)\bEOM\s+Date\b')
    if ($buildBlock.Success -and $dateBlock.Success) {
        $builds = @([regex]::Matches($buildBlock.Groups['Values'].Value,
            '\b\d{2}\.\d{1,2}\.\d+(?:\.\d+)?\b'))
        $dates = @([regex]::Matches($dateBlock.Groups['Values'].Value,
            '\b\d{1,2}-(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)-\d{2,4}\b'))
        if ($builds.Count -ge 2 -and $builds.Count -eq $dates.Count) {
            $results = @(
                for ($i=0; $i -lt $builds.Count; $i++) {
                    $d=[datetime]::MinValue
                    [string[]]$formats=@('d-MMM-yy','dd-MMM-yy','d-MMM-yyyy','dd-MMM-yyyy')
                    if ([datetime]::TryParseExact($dates[$i].Value,$formats,
                        [Globalization.CultureInfo]::InvariantCulture,
                        [Globalization.DateTimeStyles]::None,[ref]$d)) {
                        [pscustomobject]@{
                            Version = [version]$builds[$i].Value
                            ReleaseDate = $d
                        }
                    }
                }
            )
            if ($results.Count -eq $builds.Count) { return $results }
            throw "Citrix lifecycle columns aligned ($($builds.Count) builds and dates), but only $($results.Count) dates could be parsed."
        }
        throw "Citrix lifecycle Build Version/GA Date columns cannot be aligned: $($builds.Count) builds, $($dates.Count) dates."
    }
    throw "Citrix lifecycle fragment has no parseable Build Version/GA Date records: $WorkspaceLifecycleUrl"
}

function Get-InteractiveSessionSnapshot {
    # Use native WTS APIs, not localized quser output or the caller's idle time.
    if (-not ('WURebootSession.NativeV3' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace WURebootSession {
    public static class NativeV3 {
        [StructLayout(LayoutKind.Sequential)]
        private struct SessionInfo {
            public int Id; public IntPtr Station; public int State;
        }
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode, Pack=8)]
        private struct Level1 {
            public uint SessionId; public int SessionState; public int SessionFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=33)] public string Station;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=21)] public string User;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=18)] public string Domain;
            public long LogonTime, ConnectTime, DisconnectTime, LastInputTime, CurrentTime;
            public uint IncomingBytes, OutgoingBytes, IncomingFrames, OutgoingFrames, IncomingCompressedBytes, OutgoingCompressedBytes;
        }
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode, Pack=8)]
        private struct InfoEx { public uint Level; public Level1 Data; }
        public sealed class Session {
            public int Id; public string User, Domain, Station;
            public int State, LockFlag;
            public double IdleMinutes, DisconnectedMinutes;
            public long LogonFileTime, ConnectFileTime, DisconnectFileTime, LastInputFileTime, CurrentFileTime;
        }
        [DllImport("wtsapi32.dll", EntryPoint="WTSEnumerateSessionsW", SetLastError=true)]
        private static extern bool Enumerate(IntPtr server, int reserved, int version, out IntPtr buffer, out int count);
        [DllImport("wtsapi32.dll", EntryPoint="WTSQuerySessionInformationW", SetLastError=true)]
        private static extern bool Query(IntPtr server, int sessionId, int infoClass, out IntPtr buffer, out int bytes);
        [DllImport("wtsapi32.dll")]
        private static extern void WTSFreeMemory(IntPtr buffer);
        private static string QueryString(int id, int infoClass) {
            IntPtr p; int n;
            if (!Query(IntPtr.Zero,id,infoClass,out p,out n))
                throw new Win32Exception(Marshal.GetLastWin32Error(),"WTS session "+id+" identity query failed.");
            try { return p==IntPtr.Zero || n<2 ? "" : Marshal.PtrToStringUni(p); }
            finally { if(p!=IntPtr.Zero) WTSFreeMemory(p); }
        }
        private static double Minutes(long now, long then, long logon) {
            if(now<=0 || then<=0 || logon<=0 || then<logon || then>now) return -1;
            return (now-then)/(double)TimeSpan.TicksPerMinute;
        }
        public static Session[] Read() {
            IntPtr buffer; int count;
            if(!Enumerate(IntPtr.Zero,0,1,out buffer,out count))
                throw new Win32Exception(Marshal.GetLastWin32Error(),"WTSEnumerateSessions failed.");
            var result=new List<Session>();
            try {
                int size=Marshal.SizeOf(typeof(SessionInfo));
                for(int i=0;i<count;i++) {
                    var row=(SessionInfo)Marshal.PtrToStructure(IntPtr.Add(buffer,i*size),typeof(SessionInfo));
                    // Session zero is services; listeners are not user sessions.
                    if(row.Id==0 || row.State==6) continue;
                    string user=QueryString(row.Id,5);
                    if(String.IsNullOrEmpty(user)) continue;
                    string domain=QueryString(row.Id,7);
                    IntPtr p; int n;
                    if(!Query(IntPtr.Zero,row.Id,25,out p,out n))
                        throw new Win32Exception(Marshal.GetLastWin32Error(),"WTSSessionInfoEx failed for session "+row.Id+".");
                    try {
                        if(p==IntPtr.Zero || n<Marshal.SizeOf(typeof(InfoEx)))
                            throw new InvalidOperationException("Incomplete WTS extended session data.");
                        var info=(InfoEx)Marshal.PtrToStructure(p,typeof(InfoEx));
                        var d=info.Data;
                        if(info.Level!=1 || d.SessionId!=(uint)row.Id || String.IsNullOrEmpty(d.User) ||
                           !String.Equals(d.User,user,StringComparison.OrdinalIgnoreCase) || d.SessionState!=row.State)
                            throw new InvalidOperationException("Session data changed or could not be validated; retry assessment.");
                        result.Add(new Session {
                            Id=row.Id, User=user, Domain=domain, Station=Marshal.PtrToStringUni(row.Station),
                            State=d.SessionState, LockFlag=d.SessionFlags, LogonFileTime=d.LogonTime,
                            ConnectFileTime=d.ConnectTime, DisconnectFileTime=d.DisconnectTime,
                            LastInputFileTime=d.LastInputTime, CurrentFileTime=d.CurrentTime,
                            IdleMinutes=Minutes(d.CurrentTime,d.LastInputTime,d.LogonTime),
                            DisconnectedMinutes=d.SessionState==4 && d.DisconnectTime>=d.ConnectTime ?
                                Minutes(d.CurrentTime,d.DisconnectTime,d.LogonTime) : -1
                        });
                    } finally { if(p!=IntPtr.Zero) WTSFreeMemory(p); }
                }
            } finally { if(buffer!=IntPtr.Zero) WTSFreeMemory(buffer); }
            return result.ToArray();
        }
    }
}
'@ -ErrorAction Stop
    }
    if ([Environment]::OSVersion.Version -lt [version]'6.2') {
        throw 'This session assessment requires Windows 8 / Server 2012 or newer (older lock flags differ).'
    }
    [WURebootSession.NativeV3]::Read()
}

function Read-TimedYN {
    param([string]$Question,[bool]$DefaultYes=$false,[int]$Seconds=30)
    $default=if ($DefaultYes) {'Y'} else {'N'}
    try {
        if ([Console]::IsInputRedirected) { throw 'Console input is redirected.' }
        # Discard stale keys without letting a held key postpone the prompt indefinitely.
        $flush=[Diagnostics.Stopwatch]::StartNew()
        while ([Console]::KeyAvailable) {
            [void][Console]::ReadKey($true)
            if ($flush.ElapsedMilliseconds -ge 1000) { throw 'Could not clear pending input.' }
        }
        Write-Host "$Question Default: $default after $Seconds seconds. Press Y or N only (no Enter required)." -ForegroundColor Yellow
        $timer=[Diagnostics.Stopwatch]::StartNew()
        while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
            if ([Console]::KeyAvailable) {
                $key=[Console]::ReadKey($true)
                if ($key.KeyChar -in @('Y','y')) { Write-Host '      Selected Y.'; return $true }
                if ($key.KeyChar -in @('N','n')) { Write-Host '      Selected N.'; return $false }
            }
            Start-Sleep -Milliseconds 100
        }
        Write-Host "      Timeout: using $default." -ForegroundColor Yellow
        return $DefaultYes
    } catch {
        # Do not authorize destructive signout if the operator cannot cancel it.
        Write-Host "      Console key input unavailable; using N. $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Confirm-Reinstall {
    param([string]$Product,[string]$Version)
    if (Read-TimedYN -Question "$Product ($Version) is already installed. Reinstall/repair? (y/N)") {
        Write-Host "      $Product reinstall explicitly approved." -ForegroundColor Green
        return $true
    }
    Write-Host "      $Product reinstall declined; skipping." -ForegroundColor Yellow
    return $false
}

function Invoke-OptionalWorkspaceSignOut {
    # Endpoint-local session inventory; do not log off the executing session or
    # choose a target automatically when more than one user is signed in.
    try {
        $sessions=@(Get-InteractiveSessionSnapshot)
        if (-not $sessions.Count) {
            Write-Host '      No interactive users signed in; signout not needed.' -ForegroundColor Green
            return
        }
        if ($sessions.Count -ne 1) {
            Write-Issue -Step 'Before installation / signout' -Message 'Multiple interactive users detected; automatic signout skipped.'
            return
        }
        $target=$sessions[0]
        $selfSession=(Get-Process -Id $PID -ErrorAction Stop).SessionId
        if ($target.Id -eq $selfSession -or $target.LogonFileTime -le 0 -or $target.State -notin @(0,1,4,5)) {
            Write-Issue -Step 'Before installation / signout' -Message 'Executing session or unverified target; signout skipped. Use an elevated SYSTEM/RMM console in another session.'
            return
        }
        $account=if ($target.Domain) { '{0}\{1}' -f $target.Domain,$target.User } else { $target.User }
        Write-Host "      WARNING: Signing out $account (session $($target.Id)) can close applications and lose unsaved work." -ForegroundColor Red
        if (-not (Read-TimedYN -Question "Sign out $account before installation? (Y/n)" -DefaultYes $true -Seconds 30)) {
            Write-Host '      Signout declined or unavailable; continuing without signing out.' -ForegroundColor Yellow
            return
        }
        # Recheck identity and logon lifetime immediately before targeting the ID.
        $current=@(Get-InteractiveSessionSnapshot)
        if ($current.Count -ne 1 -or $current[0].Id -ne $target.Id -or
            $current[0].User -ne $target.User -or $current[0].Domain -ne $target.Domain -or
            $current[0].LogonFileTime -ne $target.LogonFileTime -or $current[0].State -notin @(0,1,4,5)) {
            Write-Issue -Step 'Before installation / signout' -Message 'Session identity or inventory changed; signout cancelled.'
            return
        }
        & "$env:SystemRoot\System32\logoff.exe" "$($target.Id)"
        $code=$LASTEXITCODE
        if ($code -ne 0) { throw "logoff.exe returned $code." }
        $wait=[Diagnostics.Stopwatch]::StartNew()
        do {
            $remaining=@(Get-InteractiveSessionSnapshot)
            if (-not $remaining.Count) {
                Write-Host '      Signout verified; no interactive users remain.' -ForegroundColor Green
                return
            }
            Start-Sleep -Seconds 1
        } while ($wait.Elapsed.TotalSeconds -lt 30)
        Write-Issue -Step 'Before installation / signout' -Message 'Signout requested, but a user session remains. Continuing with installation.'
    } catch {
        Write-Issue -Step 'Before installation / signout' -Message 'Signout could not be completed or verified; continuing with installation.' -Failure $_
    }
}

function Get-CitrixInstallerFileVersion {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
    $file = Get-Item -LiteralPath $FilePath -ErrorAction Stop
    foreach ($raw in @($file.VersionInfo.ProductVersion,$file.VersionInfo.FileVersion)) {
        if ($raw -match '\b(\d{2}\.\d{1,2}\.\d+\.\d+)\b') {
            try { return [version]$Matches[1] } catch {}
        }
    }
    return $null
}

function Get-ZoomMsiFileVersion {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
    $installer=$null; $db=$null; $view=$null; $rec=$null
    try {
        $installer=New-Object -ComObject WindowsInstaller.Installer -ErrorAction Stop
        $db=$installer.OpenDatabase($FilePath,0)
        $tick=[char]96
        $sql='SELECT ' + $tick + 'Value' + $tick + ' FROM ' + $tick + 'Property' + $tick +
             ' WHERE ' + $tick + 'Property' + $tick + " = 'ProductVersion'"
        $view=$db.OpenView($sql)
        $view.Execute()
        $rec=$view.Fetch()
        if (-not $rec) { return $null }
        $productVersion = [string]$rec.StringData(1)
        return $productVersion.Trim()
    } catch { return $null }
    finally {
        foreach ($o in @($rec,$view,$db,$installer)) {
            if ($null -ne $o) {
                try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) } catch {}
            }
        }
    }
}

function Test-InstallerSignature {
    param([string]$FilePath,[string]$Publisher)
    try {
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $false }
        $sig=Get-AuthenticodeSignature -FilePath $FilePath -ErrorAction Stop
        return ($sig.Status -eq 'Valid' -and $sig.SignerCertificate -and
            $sig.SignerCertificate.Subject -match $Publisher)
    } catch { return $false }
}

function Remove-StaleInstallers {
    param([version]$WorkspaceVersion,[version]$ZoomVersion)
    $folder='C:\VDIUpdateTools'
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { return }
    if ($WorkspaceVersion) {
        $exes=@(Get-ChildItem -Path (Join-Path $folder 'CitrixWorkspaceApp*.exe') -File -ErrorAction SilentlyContinue)
        foreach ($exe in $exes) {
            $v=Get-CitrixInstallerFileVersion -FilePath $exe.FullName
            if ($v -and $v -lt $WorkspaceVersion) {
                Remove-Item -LiteralPath $exe.FullName -Force -ErrorAction Stop
                $manifest="$($exe.FullName).sha256.json"
                if (Test-Path -LiteralPath $manifest) { Remove-Item -LiteralPath $manifest -Force }
                Write-Host "      Deleted outdated Workspace EXE: $($exe.Name) ($v)" -ForegroundColor Yellow
            }
        }
    }
    if ($ZoomVersion) {
        $msis=@(Get-ChildItem -Path (Join-Path $folder 'ZoomVDIUniversalPlugin*.msi') -File -ErrorAction SilentlyContinue)
        foreach ($msi in $msis) {
            $v=Get-ZoomMsiFileVersion -FilePath $msi.FullName
            if ($v -and (Get-ZoomStatus -Installed $v -Published $ZoomVersion) -eq 'OUTDATED') {
                Remove-Item -LiteralPath $msi.FullName -Force -ErrorAction Stop
                $manifest="$($msi.FullName).sha256.json"
                if (Test-Path -LiteralPath $manifest) { Remove-Item -LiteralPath $manifest -Force }
                Write-Host "      Deleted outdated Zoom MSI: $($msi.Name) ($v)" -ForegroundColor Yellow
            }
        }
    }
}

# Restrict removal to the Workspace client and explicitly named client components.
function Test-WorkspaceClientName {
    param([string]$Name)
    return ($Name -match '^Citrix Workspace(?: app)?(?:\s+\d{4}(?:\.\d+)?(?:\s+(?:LTSR|CU\d+))?)?(?:\s*\((?:x64|64-bit|32-bit)\))?$')
}

function Get-WorkspaceUninstallEntries {
    $paths=@(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    @(Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue | Where-Object {
        (Test-WorkspaceClientName -Name $_.DisplayName) -or
        ($_.PSChildName -eq 'CitrixOnlinePluginPackWeb' -and $_.DisplayName -match '^Citrix Workspace\b')
    })
}

function Test-WorkspaceMsiName {
    param([string]$Name)
    return ((Test-WorkspaceClientName -Name $Name) -or
        ($Name -match '^Citrix Workspace(?: app)?\s*(?:Inside|\((?:USB|SSON|Web Helper|Desktop Viewer|HDX|HDX MediaStream|Authentication Manager|Self-Service Plug-in)\))$'))
}

function Get-WorkspaceMsiProductCodes {
    $guidPattern='^\{[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}$'
    $paths=@(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $codes=@{}
    foreach ($entry in @(Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue)) {
        if (-not (Test-WorkspaceMsiName -Name $entry.DisplayName)) { continue }
        if ($entry.WindowsInstaller -eq 1 -and $entry.PSChildName -match $guidPattern) {
            $codes[$entry.PSChildName]=$entry.DisplayName
        }
        foreach ($command in @($entry.QuietUninstallString,$entry.UninstallString)) {
            if ($command -match '(?i)^\s*(?:"[^"]*\\msiexec\.exe"|(?:[A-Z]:\\[^\r\n]*\\)?msiexec(?:\.exe)?)\s+[/\-][ix]\s*(\{[0-9a-f-]{36}\})') {
                $code=$Matches[1]
                if ($code -match $guidPattern) { $codes[$code]=$entry.DisplayName }
            }
        }
    }
    # Equivalent to MSI product enumeration without triggering Win32_Product's
    # package repair scans. Context 4 selects per-machine products.
    $msi=$null
    try {
        $msi=New-Object -ComObject WindowsInstaller.Installer -ErrorAction Stop
        foreach ($product in $msi.ProductsEx('','',4)) {
            try {
                $name=[string]$product.InstallProperty('InstalledProductName')
                $code=[string]$product.ProductCode
                if ((Test-WorkspaceMsiName -Name $name) -and $code -match $guidPattern) { $codes[$code]=$name }
            } catch { continue }
        }
    } catch {
        Write-Issue -Step '5/8 MSI inventory' -Message 'Windows Installer enumeration failed; using registry product codes.' -Failure $_
    } finally {
        if ($null -ne $msi) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($msi) } catch {} }
    }
    foreach ($code in $codes.Keys) { [pscustomobject]@{Code=$code;Name=$codes[$code]} }
}

function Get-CitrixInventory {
    $registryPaths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $apps = @(Get-ItemProperty -Path $registryPaths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.DisplayVersion })
    $workspace = @($apps | Where-Object {
        (Test-WorkspaceClientName -Name $_.DisplayName) -or
        ($_.PSChildName -eq 'CitrixOnlinePluginPackWeb' -and $_.DisplayName -match '^Citrix Workspace\b')
    } | Sort-Object -Property @{ Expression = {
        try { [version]$_.DisplayVersion } catch { [version]'0.0' }
    }} -Descending | Select-Object -First 1)
    $teams = @($apps | Where-Object {
        $_.DisplayName -match '^Microsoft Teams VDI Citrix plugin$'
    } | Sort-Object -Property @{ Expression = {
        try { Convert-PublishedVersion -Text $_.DisplayVersion -Teams } catch { [version]'0.0' }
    }} -Descending | Select-Object -First 1)
    $zoom = @($apps | Where-Object {
        $_.DisplayName -match '^Zoom\s+VDI\s+Universal\s+Plugin\b'
    } | Sort-Object -Property @{ Expression = {
        try { [version]$_.DisplayVersion } catch { [version]'0.0' }
    }} -Descending | Select-Object -First 1)
    # Zoom documents this Citrix virtual channel registration.
    $zoomRegPaths = @(
        'HKLM:\SOFTWARE\WOW6432Node\Citrix\ICA Client\Engine\Configuration\Advanced\Modules\ZoomCitrixMediaPlugin',
        'HKLM:\SOFTWARE\Citrix\ICA Client\Engine\Configuration\Advanced\Modules\ZoomCitrixMediaPlugin'
    )
    $zoomCitrixRegistered = $false
    foreach ($p in $zoomRegPaths) {
        if (Test-Path $p) {
            $settings = Get-ItemProperty -Path $p -ErrorAction SilentlyContinue
            if ($settings.DriverName -eq 'ZoomMedia.dll' -or $settings.DriverNameWin32 -eq 'ZoomMedia.dll') {
                $zoomCitrixRegistered = $true
                break
            }
        }
    }
    [pscustomobject]@{
        WorkspaceVersion = if ($workspace.Count) { $workspace[0].DisplayVersion } else { $null }
        TeamsVDIVersion = if ($teams.Count) { $teams[0].DisplayVersion } else { $null }
        ZoomVDIVersion = if ($zoom.Count) { $zoom[0].DisplayVersion } else { $null }
        ZoomCitrixRegistered = $zoomCitrixRegistered
    }
}

function Get-VersionStatus {
    param([string]$Installed, [version]$Published, [switch]$Teams)
    if (-not $Installed) { return 'MISSING' }
    if ($null -eq $Published) { return 'UNKNOWN' }
    try { $v = Convert-PublishedVersion -Text $Installed -Teams:$Teams }
    catch { return 'UNCOMPARABLE' }
    if ($v -lt $Published) { return 'OUTDATED' }
    if ($v -gt $Published) { return 'NEWER THAN PUBLISHED' }
    return 'CURRENT'
}

function Show-CitrixInventory {
    param([string]$Heading)
    Write-Host $Heading -ForegroundColor Cyan
    $detected = Get-CitrixInventory
    $wsStatus = Get-VersionStatus -Installed $detected.WorkspaceVersion -Published $latestWorkspace
    $teamsStatus = Get-VersionStatus -Installed $detected.TeamsVDIVersion -Published $latestTeams -Teams
    $zoomStatus = Get-ZoomStatus -Installed $detected.ZoomVDIVersion -Published $latestZoom
    $wsDisplay = if ($detected.WorkspaceVersion) { $detected.WorkspaceVersion } else { 'NOT INSTALLED' }
    $teamsDisplay = if ($detected.TeamsVDIVersion) { $detected.TeamsVDIVersion } else { 'NOT INSTALLED' }
    $zoomDisplay = if ($detected.ZoomVDIVersion) { $detected.ZoomVDIVersion } else { 'NOT INSTALLED' }
    Write-Host "      Citrix Workspace: $wsDisplay [$wsStatus]"
    Write-Host "      Teams VDI plugin: $teamsDisplay [$teamsStatus]"
    Write-Host "      Zoom VDI Universal Plugin: $zoomDisplay [$zoomStatus]"
    $regStatus = if ($detected.ZoomCitrixRegistered) { 'DETECTED' } else { 'NOT DETECTED' }
    Write-Host "      Zoom Citrix registration: $regStatus"
    return [pscustomobject]@{
        WorkspaceVersion = $detected.WorkspaceVersion
        TeamsVDIVersion = $detected.TeamsVDIVersion
        ZoomVDIVersion = $detected.ZoomVDIVersion
        ZoomStatus = $zoomStatus
        ZoomCitrixRegistered = $detected.ZoomCitrixRegistered
        WorkspaceStatus = $wsStatus
        TeamsStatus = $teamsStatus
    }
}

function Stop-ExistingCitrixInstaller {
    # Match the two installer filenames, not Workspace application processes.
    $installerNames = @('CitrixWorkspaceApp', 'CitrixWorkspaceApp_x64')
    $running = @(Get-Process -Name $installerNames -ErrorAction SilentlyContinue)
    if (-not $running.Count) {
        Write-Host '      No existing Citrix Workspace installers running.' -ForegroundColor Green
        return
    }

    foreach ($proc in $running) {
        $processLabel = "$($proc.ProcessName) (PID $($proc.Id))"
        Write-Host "      Stopping existing installer: $processLabel" -ForegroundColor Yellow
        try {
            Stop-Process -Id $proc.Id -Force -ErrorAction Stop
        }
        catch {
            # The process might have exited between enumeration and termination.
            if (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue) {
                throw "Could not stop $processLabel. $($_.Exception.Message)"
            }
        }
    }

    Start-Sleep -Seconds 2
    $remaining = @(Get-Process -Name $installerNames -ErrorAction SilentlyContinue)
    if ($remaining.Count) {
        $names = ($remaining | ForEach-Object { "$($_.ProcessName) (PID $($_.Id))" }) -join ', '
        throw "Citrix installer process(es) still running: $names. Aborting before download."
    }
    Write-Host '      Existing installer processes terminated.' -ForegroundColor Green
}

function Get-WorkspaceRebootIndicators {
    # Read-only checks. A Windows-wide pending reboot is not proof of a Citrix failure.
    foreach ($key in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )) {
        if (Test-Path -LiteralPath $key -ErrorAction SilentlyContinue) {
            Split-Path -Leaf $key
        }
    }
    $sessionManager=Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction SilentlyContinue
    foreach ($property in @('PendingFileRenameOperations','PendingFileRenameOperations2')) {
        if ($sessionManager -and @($sessionManager.$property | Where-Object { $_ }).Count -gt 0) {
            $property
            if (@($sessionManager.$property | Where-Object { $_ -match '(?i)Citrix|CWAInstaller|TrolleyExpress' }).Count -gt 0) {
                'Citrix pending file operations'
            }
        }
    }
    $updates=Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Updates' -ErrorAction SilentlyContinue
    if ($updates -and $updates.UpdateExeVolatile) { 'UpdateExeVolatile' }
    # Scheduled Citrix continuation is especially relevant after /CleanInstall.
    foreach ($key in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce'
    )) {
        $values=Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($values) {
            foreach ($property in $values.PSObject.Properties) {
                if ($property.Name -notlike 'PS*' -and
                    ($property.Name -match '(?i)Citrix|CWAInstaller|TrolleyExpress' -or
                     ([string]$property.Value) -match '(?i)CitrixWorkspaceApp|CWAInstaller|TrolleyExpress')) {
                    'Citrix installer RunOnce continuation'
                    break
                }
            }
        }
    }
}

function Wait-WorkspaceInstallerIdle {
    param([int]$Seconds=60)
    # Wait for Citrix setup workers as well as the original launcher. Do not
    # kill unrelated msiexec processes or user applications.
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        $running=@(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessName -match '^(?:CitrixWorkspaceApp(?:_x64)?(?:_[\w.-]+)?|CWAInstaller(?:-[\w.-]+)?|TrolleyExpress)$'
        })
        if (-not $running.Count) {
            # Give child-process creation and MSI registration time to settle.
            Start-Sleep -Seconds 5
            $running=@(Get-Process -ErrorAction SilentlyContinue | Where-Object {
                $_.ProcessName -match '^(?:CitrixWorkspaceApp(?:_x64)?(?:_[\w.-]+)?|CWAInstaller(?:-[\w.-]+)?|TrolleyExpress)$'
            })
            if (-not $running.Count) { return $true }
        }
        Start-Sleep -Seconds 2
    } while ($timer.Elapsed.TotalSeconds -lt $Seconds)
    Write-Host "      [DIAG] Citrix setup workers still active: $($running.ProcessName -join ', ')." -ForegroundColor Yellow
    return $false
}

function Get-WorkspaceSetupLogs {
    param([datetime]$Since)
    $roots=@()
    foreach ($base in @($env:ProgramFiles,${env:ProgramFiles(x86)})) {
        if ($base) {
            $roots+=(Join-Path $base 'Citrix\Logs')
            $roots+=(Join-Path $base 'Citrix\ICA Client')
        }
    }
    if ($env:LOCALAPPDATA) { $roots+=(Join-Path $env:LOCALAPPDATA 'Citrix\Logs') }
    $roots | Sort-Object -Unique | ForEach-Object {
        if (Test-Path -LiteralPath $_ -PathType Container) {
            Get-ChildItem -LiteralPath $_ -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
                $_.LastWriteTime -ge $Since -and $_.Extension -in @('.log','.txt') -and
                ($_.FullName -match '(?i)CTXWorkspaceInstallLogs|CWAInstaller|TrolleyExpress' -or $_.Name -match '(?i)install|setup|msi')
            }
        }
    } | Sort-Object -Property LastWriteTime -Descending | Select-Object -First 12
}

function Show-WorkspaceSetupErrors {
    param([datetime]$Since)
    try {
        $logs=@(Get-WorkspaceSetupLogs -Since $Since)
        if (-not $logs.Count) {
            Write-Host '      [DIAG] No newly written Citrix installer logs located. Check Program Files (x86)\Citrix\Logs, Program Files\Citrix\Logs and the installing account local Citrix\Logs.' -ForegroundColor Yellow
            return
        }
        foreach ($log in $logs) {
            Write-Host "      [DIAG] Citrix setup log: $($log.FullName)" -ForegroundColor Yellow
            $lines=@(Get-Content -LiteralPath $log.FullName -Tail 350 -ErrorAction SilentlyContinue | Select-String -Pattern '0x80004005|2147467259|Return value 3|(?:error|fail(?:ed|ure)?)\s*[:=]|(?:reboot|restart).{0,45}(?:required|pending)|(?:required|pending).{0,45}(?:reboot|restart)|MainEngineThread is returning' | Select-Object -Last 6)
            foreach ($line in $lines) {
                $message=$line.Line.Trim()
                if ($message.Length -gt 700) { $message=$message.Substring(0,700)+'...' }
                Write-Host "      [DIAG] $message" -ForegroundColor Yellow
            }
        }
    } catch {
        Write-Host "      [DIAG] Citrix setup log inspection incomplete: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

function Invoke-CitrixInstaller {
    param([Parameter(Mandatory)][string]$Arguments, [Parameter(Mandatory)][string]$Action,
          [string]$FilePath=$Path, [int[]]$SuccessCodes=@(0,3010))
    $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -PassThru -ErrorAction Stop
    try { Wait-Process -InputObject $process -Timeout 1800 -ErrorAction Stop }
    catch {
        # Do not start another installer while a timed-out process we launched
        # is still running. Terminate that process only; do not kill MSI service.
        if (-not $process.HasExited) {
            try { Stop-Process -InputObject $process -Force -ErrorAction Stop; $process.WaitForExit(10000) | Out-Null }
            catch { Write-Issue -Step $Action -Message 'Timed-out installer process could not be stopped; later attempts may report installer busy.' -Failure $_ }
        }
        throw "$Action timed out or could not be monitored: $($_.Exception.Message)"
    }
    $process.Refresh()
    $exitCode = $process.ExitCode
    if ($null -eq $exitCode -or $exitCode -notin $SuccessCodes) {
        if ($null -eq $exitCode) { throw "$Action failed (exit code unavailable)." }
        $hex=[BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$exitCode),0).ToString('X8')
        throw "$Action failed (exit code: $exitCode / 0x$hex)."
    }
    Write-Host "      $Action complete. Exit code: $exitCode" -ForegroundColor Green
    return $exitCode
}


function Get-RegisteredWorkspaceUninstallCommands {
    # CTX695564 recommends using the registered uninstaller rather than guessing
    # a TrolleyExpress path. Never execute another user's registry commands.
    $seen=@{}
    foreach ($entry in @(Get-WorkspaceUninstallEntries)) {
        foreach ($raw in @($entry.QuietUninstallString,$entry.UninstallString)) {
            if (-not $raw) { continue }
            $command=[Environment]::ExpandEnvironmentVariables([string]$raw)
            if ($command -notmatch '^\s*(?:"(?<Exe>[^"]+\.exe)"|(?<Exe>[A-Za-z]:\\[^\r\n]*?\.exe))\s*(?<Args>.*)$') { continue }
            $exe=$Matches['Exe']; $argsText=$Matches['Args']
            if ($exe -notmatch '^[A-Za-z]:\\' -or [IO.Path]::GetFileName($exe) -notmatch '^(?:CitrixWorkspaceApp(?:_x64)?|CWAInstaller(?:-[\w.-]+)?|TrolleyExpress)\.exe$') { continue }
            if ($argsText -notmatch '(?i)(?:^|\s)/uninstall(?:\s|$)') { continue }
            if ($argsText -notmatch '(?i)(?:^|\s)/silent(?:\s|$)') { $argsText+=' /silent' }
            if (-not (Test-InstallerSignature -FilePath $exe -Publisher '(?i)(?:Citrix Systems|Cloud Software Group)')) {
                Write-Issue -Step '5/8 Workspace uninstall' -Message "Registered uninstaller missing or not Citrix-signed: $exe"
                continue
            }
            $key="$exe|$argsText"
            if (-not $seen.ContainsKey($key)) {
                $seen[$key]=$true
                [pscustomobject]@{FilePath=$exe;Arguments=$argsText}
            }
        }
    }
}

function Invoke-WorkspaceRemoval {
    param([bool]$VerifiedInstallerReady)
    $reboot=$false; $attempted=$false; $completed=$false
    # The registered uninstall command can succeed even when the CDN is offline.
    foreach ($command in @(Get-RegisteredWorkspaceUninstallCommands)) {
        $attempted=$true
        try {
            Write-Host "      Trying registered Citrix uninstaller: $($command.FilePath)" -ForegroundColor Cyan
            $code=Invoke-CitrixInstaller -FilePath $command.FilePath -Arguments $command.Arguments -Action 'Registered Workspace uninstall'
            if ($code -eq 3010) { $reboot=$true }
            if (-not @(Get-WorkspaceUninstallEntries).Count -and -not (Get-CitrixInventory).WorkspaceVersion) { $completed=$true; break }
        } catch {
            Write-Issue -Step '5/8 Registered Workspace uninstall' -Message 'Registered removal failed; trying another method.' -Failure $_
        }
    }
    if (-not $completed -and $VerifiedInstallerReady -and (Test-WorkspaceInstallerVerified -FilePath $NativeX64Path -ExpectedHash $workspaceVerifiedSha -Version $workspaceInstallVersion)) {
        $attempted=$true
        try {
            $code=Invoke-CitrixInstaller -FilePath $NativeX64Path -Arguments '/silent /uninstall' -Action 'Workspace installer uninstall'
            if ($code -eq 3010) { $reboot=$true }
            if (-not @(Get-WorkspaceUninstallEntries).Count -and -not (Get-CitrixInventory).WorkspaceVersion) { $completed=$true }
        } catch {
            Write-Issue -Step '5/8 Workspace installer uninstall' -Message 'Installer removal failed; trying MSI product-code removal.' -Failure $_
        }
    }
    if (-not $completed) {
        foreach ($product in @(Get-WorkspaceMsiProductCodes)) {
            $attempted=$true
            try {
                Write-Host "      Trying MSI removal: $($product.Name) $($product.Code)" -ForegroundColor Cyan
                $code=Invoke-CitrixInstaller -FilePath "$env:SystemRoot\System32\msiexec.exe" -Arguments "/x $($product.Code) /qn /norestart" -Action "MSI uninstall ($($product.Name))" -SuccessCodes @(0,1605,1614,3010)
                if ($code -eq 3010) { $reboot=$true }
            } catch {
                Write-Issue -Step '5/8 Workspace MSI uninstall' -Message "MSI removal failed for $($product.Name); continuing." -Failure $_
            }
        }
        $remainingMsi=@(Get-WorkspaceMsiProductCodes)
        $completed=(-not @(Get-WorkspaceUninstallEntries).Count -and -not (Get-CitrixInventory).WorkspaceVersion -and -not $remainingMsi.Count)
    }
    if ($completed) {
        Write-Host '      Workspace client registration is absent after removal attempt.' -ForegroundColor Green
    } elseif (-not $attempted) {
        Write-Issue -Step '5/8 Workspace uninstall' -Message 'No usable registered uninstaller or Workspace MSI product code found; proceeding to /CleanInstall.'
    } else {
        Write-Issue -Step '5/8 Workspace uninstall' -Message 'Workspace registration remains; proceeding to /CleanInstall.'
    }
    if ($reboot) { return 3010 }
    if ($completed) { return 0 }
    return $null
}

# Issue messages are intentionally printed only when there is a failure or warning.
$script:Issues = New-Object System.Collections.ArrayList

function Write-Issue {
    param([string]$Step,[string]$Message,
          [ValidateSet('ERROR','WARNING')][string]$Severity='WARNING',
          [System.Management.Automation.ErrorRecord]$Failure)
    $color = if ($Severity -eq 'ERROR') {'Red'} else {'Yellow'}
    Write-Host "      [$Severity] [$Step] $Message" -ForegroundColor $color
    if ($Failure) {
        Write-Host "      [DIAG] Exception=$($Failure.Exception.GetType().Name); Message=$($Failure.Exception.Message)" -ForegroundColor DarkYellow
        if ($Failure.FullyQualifiedErrorId) { Write-Host "      [DIAG] ErrorId=$($Failure.FullyQualifiedErrorId)" -ForegroundColor DarkYellow }
        if ($Failure.InvocationInfo.ScriptLineNumber) {
            Write-Host "      [DIAG] ScriptLine=$($Failure.InvocationInfo.ScriptLineNumber)" -ForegroundColor DarkYellow
        }
    }
    [void]$script:Issues.Add([pscustomobject]@{Severity=$Severity;Step=$Step;Message=$Message})
}

function Download-Quietly {
    param([string]$Uri,[string]$Destination)
    if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force }
    # Quiet download; stdout is captured so only failure emits HTTP status.
    $http = & curl.exe --silent --location --fail --retry 3 --connect-timeout 20 --output $Destination --write-out '%{http_code}' $Uri
    $code = $LASTEXITCODE
    $size = 0
    if (Test-Path -LiteralPath $Destination -PathType Leaf) { $size = (Get-Item -LiteralPath $Destination).Length }
    if ($code -ne 0 -or $size -lt 1MB) {
        throw "curl exit=$code; HTTP=$http; bytes=$size; URL=$Uri"
    }
}

# Publisher hashes are only available for some releases.
# All other cache hits require a stored local SHA-256 AND independent source freshness.
function Get-RemoteFingerprint {
    param([string]$Uri)
    try {
        $response = Invoke-WebRequest -Uri $Uri -Method Head -UseBasicParsing -TimeoutSec 30 -MaximumRedirection 10 -ErrorAction Stop
        $etag = [string]$response.Headers['ETag']
        $modified = [string]$response.Headers['Last-Modified']
        $length = [string]$response.Headers['Content-Length']
        # An ETag may be a weak validator (W/...), which is not byte-for-byte.
        $strongETag = if ($etag -and -not $etag.StartsWith('W/')) { $etag } else { '' }
        if (-not $strongETag -and (-not $modified -or -not $length)) { return $null }
        return [pscustomobject]@{ ETag=$strongETag; LastModified=$modified; Length=$length }
    } catch { return $null }
}

function Test-Sha256Match {
    param([string]$Destination,[string]$ExpectedHash)
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf)) { return $false }
    if ((Get-Item -LiteralPath $Destination).Length -lt 1MB) { return $false }
    if ($ExpectedHash -notmatch '^[a-fA-F0-9]{64}$') { return $false }
    try {
        return ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256 -ErrorAction Stop).Hash -eq $ExpectedHash)
    } catch { return $false }
}

function Test-RemoteFingerprintMatch {
    param([object]$Current,[object]$Recorded)
    if (-not $Current -or -not $Recorded) { return $false }
    if ($Current.ETag -and $Recorded.ETag) { return ($Current.ETag -ceq $Recorded.ETag) }
    return ($Current.LastModified -and $Current.Length -and
        $Current.LastModified -ceq $Recorded.LastModified -and
        $Current.Length -eq $Recorded.Length)
}

function Download-WithShaCache {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$Identity,
        [string]$PublishedHash = '',
        [switch]$VersionedUri
    )

    $manifestPath = "$Destination.sha256.json"
    if ($PublishedHash -and (Test-Sha256Match -Destination $Destination -ExpectedHash $PublishedHash)) {
        Write-Host "      Cached installer matches vendor-published SHA-256; download skipped: $Destination" -ForegroundColor Green
        return
    }

    # The source URI containing a published version is considered a stable
    # version-specific identity; evergreen URLs MUST be checked remotely each run.
    $fingerprint = $null
    if (-not $VersionedUri) { $fingerprint = Get-RemoteFingerprint -Uri $Uri }
    if ((Test-Path -LiteralPath $Destination -PathType Leaf) -and
        (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        try {
            $cache = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $matchesIdentity = ($cache.Identity -ceq $Identity -and $cache.Uri -ceq $Uri)
            $matchesContent = if ($PublishedHash) { Test-Sha256Match -Destination $Destination -ExpectedHash $PublishedHash } else { Test-Sha256Match -Destination $Destination -ExpectedHash ([string]$cache.SHA256) }
            $matchesFreshness = if ($VersionedUri) { $true } else {
                Test-RemoteFingerprintMatch -Current $fingerprint -Recorded $cache.Remote
            }
            if ($matchesIdentity -and $matchesContent -and $matchesFreshness) {
                Write-Host "      Local SHA-256 cache validated; download skipped: $Destination" -ForegroundColor Green
                return
            }
        } catch {
            # Invalid or stale manifest causes a normal download. Never trust it.
        }
    }

    # Existing Download-Quietly always deletes the old file before writing.
    # Download and check size first, then create a new digest manifest.
    Download-Quietly -Uri $Uri -Destination $Destination
    $newHash = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($PublishedHash -and $newHash -ne $PublishedHash) {
        Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $manifestPath -Force -ErrorAction SilentlyContinue
        throw "Downloaded file SHA-256 does not match the official published checksum. URL: $Uri"
    }
    $cacheItem = [pscustomobject]@{
        Identity = $Identity
        Uri = $Uri
        SHA256 = $newHash
        Remote = if ($VersionedUri) { $null } else { Get-RemoteFingerprint -Uri $Uri }
    }
    $cacheItem | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8 -ErrorAction Stop
}

function Show-ZoomIntegrationDiagnostics {
    Write-Host '      [DIAG] Zoom Citrix plugin registry and file checks:' -ForegroundColor Yellow
    foreach ($hklmRoot in @('HKLM:\SOFTWARE\WOW6432Node','HKLM:\SOFTWARE')) {
        $base = "$hklmRoot\Citrix\ICA Client\Engine\Configuration\Advanced\Modules"
        $plugPath = "$base\ZoomCitrixMediaPlugin"
        $icaPath = "$base\ICA 3.0"
        $plug = Get-ItemProperty -Path $plugPath -ErrorAction SilentlyContinue
        $ica = Get-ItemProperty -Path $icaPath -ErrorAction SilentlyContinue
        if ($plug) {
            Write-Host "      [DIAG] $plugPath : DriverName=$($plug.DriverName), DriverNameWin32=$($plug.DriverNameWin32), ZoomPath=$($plug.ZoomPath)" -ForegroundColor Yellow
        } else {
            Write-Host "      [DIAG] MISSING: $plugPath" -ForegroundColor Yellow
        }
        if ($ica) {
            Write-Host "      [DIAG] $icaPath : VirtualDriverEx=$($ica.VirtualDriverEx)" -ForegroundColor Yellow
        } else {
            Write-Host "      [DIAG] MISSING: $icaPath" -ForegroundColor Yellow
        }
    }
    $dirs = @()
    foreach ($regPath in @('HKLM:\SOFTWARE\Citrix\Install\ICA Client','HKLM:\SOFTWARE\WOW6432Node\Citrix\Install\ICA Client')) {
        $entry = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
        if ($entry -and $entry.InstallFolder) { $dirs += [string]$entry.InstallFolder }
    }
    foreach ($base in @([Environment]::GetFolderPath('ProgramFiles'),[Environment]::GetFolderPath('ProgramFilesX86'))) {
        if ($base) { $dirs += (Join-Path $base 'Citrix\ICA Client') }
    }
    foreach ($dir in @($dirs | Sort-Object -Unique)) {
        $dll = Join-Path $dir 'ZoomMedia.dll'
        $presence = if (Test-Path -LiteralPath $dll -PathType Leaf) {'FOUND'} else {'MISSING'}
        Write-Host "      [DIAG] $presence : $dll" -ForegroundColor Yellow
    }
    Write-Host '      [DIAG] Suggested recovery: Zoom VDI Plugin Management > Diagnostics > Diagnose/Repair.' -ForegroundColor Yellow
}

function Show-ZoomMsiErrors {
    param([string]$Log)
    if (Test-Path -LiteralPath $Log) {
        Write-Host "      [DIAG] MSI log: $Log" -ForegroundColor Yellow
        $entries = @(Select-String -LiteralPath $Log -Pattern 'Return value 3','Error 1[0-9]{3}','MainEngineThread is returning' | Select-Object -Last 8)
        foreach ($entry in $entries) { Write-Host "      [DIAG] MSI line $($entry.LineNumber): $($entry.Line.Trim())" -ForegroundColor Yellow }
    } else {
        Write-Host "      [DIAG] MSI log not found: $Log" -ForegroundColor Yellow
    }
}

# Non-destructive version checks continue independently if a vendor page fails.
Write-Host '[1/8] Checking current published versions...' -ForegroundColor Cyan
$latestWorkspace=$null; $latestTeams=$null; $latestZoom=$null
$zoomPublished=$null; $workspacePublishedSha=$null; $workspaceVerifiedSha=$null
$workspaceInstallVersion=$null
$script:WorkspaceVersionSource='Unknown'
try {
    $latestWorkspace=Get-WorkspacePublishedVersion
    Write-Host "      Workspace current release published: $latestWorkspace ($script:WorkspaceVersionSource)"
} catch {
    Write-Issue -Step '1/8 Workspace release' -Message 'Lookup failed; version audit will be UNKNOWN.' -Failure $_
}
if ($latestWorkspace) {
    try { $workspacePublishedSha=Get-WorkspacePublishedSha256 }
    catch {
        Write-Issue -Step '1/8 Citrix checksum' -Message 'Published native x64 checksum unavailable; a fresh exact-version Citrix CDN download will be checked for a valid publisher signature and matching version.' -Failure $_
    }
}
try {
    $latestTeams=Get-TeamsPublishedVersion
    Write-Host "      Teams VDI published: $latestTeams"
} catch {
    Write-Issue -Step '1/8 Teams release' -Message 'Lookup failed; version audit will be UNKNOWN.' -Failure $_
}
try {
    $zoomPublished=Get-ZoomPublishedPlugin
    $latestZoom=$zoomPublished.Version
    Write-Host "      Zoom VDI published: $latestZoom"
} catch {
    Write-Issue -Step '1/8 Zoom release' -Message 'Lookup failed; version audit will be UNKNOWN.' -Failure $_
}

Write-Host '[2/8] Pre-installation inventory and installation decisions:' -ForegroundColor Cyan
$before=$null
try { $before=Show-CitrixInventory '      Installed versions:' }
catch {
    Write-Issue -Step '2/8 Local inventory' -Severity 'ERROR' -Message 'Inventory failed; no changes will be made.' -Failure $_
}
$canInstall=($null -ne $before)
$workspaceWantsInstall=$false
$workspacePresent=$false
$zoomWantsInstall=$false
$workspaceReady=$false
$zoomReady=$false
$uninstallCode=$null
$installCode=$null
$zoomCode=$null
$zoomDownloadError=$null
$workspaceInstallFailed=$false
$workspaceInstallAttempted=$false
$workspaceRestartRequired=$false
$workspaceRebootBefore=@()
$zoomLog=$null

if ($before) {
    # Missing or outdated products are updated automatically.
    # Current, newer-than-published, or unknown versions require explicit consent.
    $workspacePresent=([bool]$before.WorkspaceVersion -or @(Get-WorkspaceUninstallEntries).Count -gt 0)
    if ($before.WorkspaceStatus -eq 'OUTDATED' -or ($before.WorkspaceStatus -eq 'MISSING' -and -not $workspacePresent)) {
        $workspaceWantsInstall=$true
        Write-Host "      DECISION Workspace: $($before.WorkspaceStatus); upgrade/install required, no consent prompt."
    } else {
        Write-Host "      DECISION Workspace: $($before.WorkspaceStatus); reinstall requires consent."
        $workspaceWantsInstall=Confirm-Reinstall -Product 'Citrix Workspace' -Version $before.WorkspaceVersion
        if (-not $workspaceWantsInstall) {
            Write-Host '      DECISION Workspace: skipped because reinstall consent was not granted.' -ForegroundColor Yellow
        }
    }
    if ($before.ZoomStatus -in @('MISSING','OUTDATED')) {
        $zoomWantsInstall=$true
        Write-Host "      DECISION Zoom VDI: $($before.ZoomStatus); update/install required, no consent prompt."
    } else {
        Write-Host "      DECISION Zoom VDI: $($before.ZoomStatus); reinstall requires consent."
        $zoomWantsInstall=Confirm-Reinstall -Product 'Zoom VDI Universal Plugin' -Version $before.ZoomVDIVersion
        if (-not $zoomWantsInstall) {
            Write-Host '      DECISION Zoom VDI: skipped because reinstall consent was not granted.' -ForegroundColor Yellow
        }
    }

    if ($workspaceWantsInstall -and $before.WorkspaceStatus -eq 'NEWER THAN PUBLISHED') {
        $workspaceWantsInstall=$false
        Write-Issue -Step '2/8 Workspace decision' -Message 'Refusing removal because the published replacement is older than the installed version (downgrade protection).'
    }
    if ($workspaceWantsInstall -and $workspacePresent) {
        Write-Host '      DECISION Workspace: explicit uninstall followed by /CleanInstall, independent of installer availability.'
    }
}

Write-Host '[3/8] Checking for existing Citrix Workspace installers...' -ForegroundColor Cyan
if ($workspaceWantsInstall -and $canInstall) {
    try { Stop-ExistingCitrixInstaller }
    catch {
        $canInstall=$false
        Write-Issue -Step '3/8 Existing installers' -Severity 'ERROR' -Message 'Could not stop installer; Citrix changes will be skipped.' -Failure $_
    }
} else {
    Write-Host '      Installer cleanup skipped: Workspace installation was not requested or preflight failed.' -ForegroundColor Green
}

Write-Host '[4/8] Checking installer cache and obtaining current installers...' -ForegroundColor Cyan
try {
    New-Item -Path 'C:\VDIUpdateTools' -ItemType Directory -Force | Out-Null
    # Retain existing Workspace recovery media until a successful replacement.
    Remove-StaleInstallers -WorkspaceVersion $null -ZoomVersion $latestZoom
} catch {
    Write-Issue -Step '4/8 Cache cleanup' -Message 'Stale installer cleanup failed; local Workspace removal will still be attempted, and the installer will be rechecked.' -Failure $_
}

function Test-WorkspaceInstallerVerified {
    param([string]$FilePath,[string]$ExpectedHash,[version]$Version)
    if (-not $Version -or -not (Test-Sha256Match -Destination $FilePath -ExpectedHash $ExpectedHash)) { return $false }
    if ((Get-CitrixInstallerFileVersion -FilePath $FilePath) -ne $Version) { return $false }
    return (Test-InstallerSignature -FilePath $FilePath -Publisher '(?i)(?:Citrix Systems|Cloud Software Group)')
}

function Initialize-WorkspaceInstaller {
    param([Parameter(Mandatory)][version]$TargetVersion, [string]$PublishedHash,
          [Parameter(Mandatory)][ref]$VerifiedHash, [switch]$Retry)
    $VerifiedHash.Value=$null
    $candidate=$null
    try {
        if (-not $TargetVersion) { throw 'Current Workspace version unavailable.' }
        $originalVersion=$null
        if ($before.WorkspaceVersion) {
            try { $originalVersion=Convert-PublishedVersion -Text $before.WorkspaceVersion } catch {}
        }
        if ($originalVersion -and $TargetVersion -lt $originalVersion) {
            throw "Refusing a downgrade from $originalVersion to $TargetVersion."
        }
        if ($PublishedHash -and (Test-WorkspaceInstallerVerified -FilePath $NativeX64Path -ExpectedHash $PublishedHash -Version $TargetVersion)) {
            $VerifiedHash.Value=$PublishedHash
            Write-Host "      Cached native x64 Workspace $TargetVersion matches expected SHA-256 and Citrix signature." -ForegroundColor Green
            return $true
        }
        # An administrator may stage the exact versioned, online x64 installer
        # in the neutral cache. Never trust a local file solely by its filename.
        $versionedCache=Join-Path (Split-Path -Parent $NativeX64Path) ('CitrixWorkspaceApp_x64_' + $TargetVersion + '.exe')
        if ($PublishedHash -and (Test-WorkspaceInstallerVerified -FilePath $versionedCache -ExpectedHash $PublishedHash -Version $TargetVersion)) {
            Copy-Item -LiteralPath $versionedCache -Destination $NativeX64Path -Force -ErrorAction Stop
            $VerifiedHash.Value=$PublishedHash
            Write-Host "      Verified staged native x64 installer: $TargetVersion." -ForegroundColor Green
            return $true
        }
        $officialUrl="https://downloadplugins.citrix.com/ReceiverUpdates/Prod/Receiver/Win/CitrixWorkspaceApp_x64_$TargetVersion.exe"
        # An override is accepted only if an independent release hash is known.
        $citrixUrl=if ($PublishedHash -and $TargetVersion -eq $latestWorkspace -and $WorkspaceX64DownloadUrlOverride) {
            $WorkspaceX64DownloadUrlOverride
        } else { $officialUrl }
        $candidate=Join-Path (Split-Path -Parent $NativeX64Path) ('CitrixWorkspaceApp_x64_' + $TargetVersion + '_' + [guid]::NewGuid().ToString('N') + '.exe')
        Write-Host "      Downloading native x64 Workspace $TargetVersion..." -ForegroundColor Cyan
        Download-Quietly -Uri $citrixUrl -Destination $candidate
        $version=Get-CitrixInstallerFileVersion -FilePath $candidate
        if (-not $version -or $version -ne $TargetVersion) {
            throw "Download metadata ($version) differs from published $TargetVersion."
        }
        if (-not (Test-InstallerSignature -FilePath $candidate -Publisher '(?i)(?:Citrix Systems|Cloud Software Group)')) {
            throw 'Downloaded Workspace EXE lacks a valid Citrix publisher signature.'
        }
        $actualHash=(Get-FileHash -LiteralPath $candidate -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($PublishedHash -and $actualHash -ne $PublishedHash) {
            throw 'Downloaded Workspace EXE does not match the published native x64 SHA-256.'
        }
        if (-not $PublishedHash) {
            Write-Issue -Step 'Workspace x64 verification' -Message 'No independently published SHA-256. Fresh exact-version x64 download from the official Citrix CDN has a valid publisher signature and matching version; local SHA-256 will reverify these bytes before execution.'
        }
        Move-Item -LiteralPath $candidate -Destination $NativeX64Path -Force -ErrorAction Stop
        $candidate=$null
        $VerifiedHash.Value=$actualHash
        Write-Host "      Verified Citrix x64 installer: $version." -ForegroundColor Green
        return $true
    } catch {
        $step=if ($Retry) { '6/8 Citrix x64 retry' } else { '4/8 Citrix x64 preparation' }
        Write-Issue -Step $step -Message  "Native x64 installer $TargetVersion unavailable or unverified; trying other eligible recovery options." -Failure $_
        return $false
    } finally {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { Remove-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue }
    }
}

function Initialize-WorkspaceWithFallback {
    param([Parameter(Mandatory)][ref]$SelectedVersion,
          [Parameter(Mandatory)][ref]$SelectedHash, [switch]$Retry)
    $SelectedVersion.Value=$null
    $SelectedHash.Value=$null
    if (-not $latestWorkspace) {
        Write-Issue -Step 'Workspace installer selection' -Message 'Published current-release version unknown; cannot select an automatic upgrade target.'
        return $false
    }
    $hash=$null
    if (Initialize-WorkspaceInstaller -TargetVersion $latestWorkspace -PublishedHash $workspacePublishedSha -VerifiedHash ([ref]$hash) -Retry:$Retry) {
        $SelectedVersion.Value=$latestWorkspace
        $SelectedHash.Value=$hash
        return $true
    }
    # Never silently downgrade. Try the highest previous generally available
    # current release at or above the originally installed version. The
    # published latest version stays separate from the actual install target.
    $floor=$null
    if ($before.WorkspaceVersion) {
        try { $floor=Convert-PublishedVersion -Text $before.WorkspaceVersion } catch {}
    }
    if ($workspacePresent -and -not $floor) {
        Write-Issue -Step 'Workspace recovery' -Message 'Installed version cannot be compared; automatic fallback to an older advertised release is not safe.'
        return $false
    }
    $records=@($script:WorkspaceKnownReleases)
    if (-not $records.Count) {
        try {
            $records=@(Get-WorkspaceLifecycleRecords | Where-Object { $_.ReleaseDate.Date -le (Get-Date).Date })
            $script:WorkspaceKnownReleases=$records
        } catch {
            Write-Issue -Step 'Workspace recovery' -Message 'Could not refresh prior generally available current releases.' -Failure $_
        }
    }
    $eligible=@($records | ForEach-Object { $_.Version } | Where-Object {
        $_ -lt $latestWorkspace -and (-not $floor -or $_ -ge $floor)
    })
    # The original installed version is also a repair candidate if it was
    # omitted from the public lifecycle table; it must still pass verification.
    if ($floor -and $floor -lt $latestWorkspace) { $eligible+= $floor }
    $eligible=@($eligible | Sort-Object -Descending -Unique | Select-Object -First 3)
    # Always keep the original version as a last repair candidate.
    if ($floor -and $floor -lt $latestWorkspace -and $floor -notin $eligible) { $eligible+= $floor }
    foreach ($target in $eligible) {
        $recoveryHash=$null
        try { $recoveryHash=Get-WorkspaceWingetX64Hash -Version $target }
        catch {
            Write-Issue -Step 'Workspace recovery checksum' -Message "No exact-version WinGet x64 hash for $target; attempting fresh signed Citrix CDN download." -Failure $_
        }
        Write-Host "      Latest installer unavailable; trying recovery release $target (no downgrade)." -ForegroundColor Yellow
        $hash=$null
        if (Initialize-WorkspaceInstaller -TargetVersion $target -PublishedHash $recoveryHash -VerifiedHash ([ref]$hash) -Retry:$Retry) {
            $SelectedVersion.Value=$target
            $SelectedHash.Value=$hash
            Write-Issue -Step 'Workspace recovery' -Message "Latest advertised release $latestWorkspace unavailable; verified fallback $target selected. This is not a successful upgrade to latest."
            return $true
        }
    }
    return $false
}


if ($workspaceWantsInstall -and $canInstall) {
    $workspaceReady=Initialize-WorkspaceWithFallback -SelectedVersion ([ref]$workspaceInstallVersion) -SelectedHash ([ref]$workspaceVerifiedSha)
    if ($workspaceReady -and $workspacePresent -and $before.WorkspaceStatus -eq 'OUTDATED' -and (Get-VersionStatus -Installed $before.WorkspaceVersion -Published $workspaceInstallVersion) -eq 'CURRENT') {
        Write-Host "      Latest release could not be downloaded. A verified same-version repair installer is available: $workspaceInstallVersion." -ForegroundColor Yellow
        $workspaceWantsInstall=Confirm-Reinstall -Product 'Citrix Workspace recovery' -Version $before.WorkspaceVersion
    }
    if (-not $workspaceReady -and $workspacePresent) {
        Write-Host '      WARNING: No verified latest OR recovery installer is available. Removing Workspace could leave it unusable.' -ForegroundColor Red
        # Explicit removal is still allowed even without an installer, but do
        # not automatically repeat destructive removal after a known CDN failure.
        $workspaceWantsInstall=Read-TimedYN -Question 'Attempt Workspace removal even though no verified replacement is available? (y/N)' -DefaultYes $false -Seconds 30
        if (-not $workspaceWantsInstall) {
            Write-Issue -Step '4/8 Workspace decision' -Message 'No verified replacement; removal declined. Workspace upgrade was not completed.'
        }
    }
} else {
    Write-Host '      Workspace download skipped: consent declined, downgrade prevented, or preflight failed.' -ForegroundColor Green
}

if ($zoomWantsInstall -and $zoomPublished) {
    try {
        $cachedVersion=Get-ZoomMsiFileVersion -FilePath $ZoomPath
        if ($cachedVersion -and
            (Get-ZoomStatus -Installed $cachedVersion -Published $latestZoom) -eq 'CURRENT' -and
            (Test-InstallerSignature -FilePath $ZoomPath -Publisher 'Zoom')) {
            $zoomReady=$true
            Write-Host "      Cached Zoom MSI $cachedVersion verified; skipping download." -ForegroundColor Green
        } else {
            if (Test-Path -LiteralPath $ZoomPath) {
                Remove-Item -LiteralPath $ZoomPath -Force -ErrorAction Stop
                $manifest="$ZoomPath.sha256.json"
                if (Test-Path -LiteralPath $manifest) { Remove-Item -LiteralPath $manifest -Force }
                Write-Host '      Removed outdated/unverified Zoom MSI.' -ForegroundColor Yellow
            }
            try {
                Download-WithShaCache -Uri $zoomPublished.Url -Destination $ZoomPath -Identity "ZoomVDI-x64-$latestZoom" -VersionedUri
            } catch {
                $versionedError=$_
                Write-Host '      [DIAG] Zoom versioned URL failed; trying official evergreen endpoint.' -ForegroundColor Yellow
                try {
                    $evergreenZoom='https://zoom.us/download/vdi/ZoomVDIUniversalPluginx64.msi?archType=x64'
                    Download-WithShaCache -Uri $evergreenZoom -Destination $ZoomPath -Identity 'ZoomVDI-x64-Evergreen'
                } catch {
                    Write-Issue -Step '4/8 Zoom versioned URL' -Message 'Versioned and evergreen sources failed.' -Failure $versionedError
                    throw
                }
            }
            $newVersion=Get-ZoomMsiFileVersion -FilePath $ZoomPath
            if (-not $newVersion -or (Get-ZoomStatus -Installed $newVersion -Published $latestZoom) -ne 'CURRENT') {
                throw "Downloaded Zoom MSI version '$newVersion' failed comparison with published '$latestZoom' (Windows MSI may omit the patch component)."
            }
            if (-not (Test-InstallerSignature -FilePath $ZoomPath -Publisher 'Zoom')) {
                throw 'Downloaded Zoom MSI has no valid Zoom publisher signature.'
            }
            $zoomReady=$true
            Write-Host "      Verified current Zoom MSI: $newVersion." -ForegroundColor Green
        }
    } catch {
        $zoomReady=$false
        $zoomDownloadError='Current Zoom MSI unavailable or invalid.'
        Write-Issue -Step '4/8 Zoom MSI' -Severity 'ERROR' -Message 'Zoom installer could not be prepared; installed Zoom remains untouched.' -Failure $_
    }
} elseif ($zoomWantsInstall) {
    $zoomDownloadError='Published Zoom installer URL unavailable.'
    Write-Issue -Step '4/8 Zoom MSI' -Message $zoomDownloadError
} else {
    Write-Host '      Zoom download skipped: plugin is current and reinstall was declined, or an upgrade was not requested.' -ForegroundColor Green
}

# Signout precedes a pending removal or installation, even if no new installer
# is ready yet. A fresh install with no usable installer does not need signout.
if (($workspaceWantsInstall -and $canInstall -and ($workspacePresent -or $workspaceReady)) -or
    ($zoomWantsInstall -and $zoomReady)) {
    Invoke-OptionalWorkspaceSignOut
}

Write-Host '[5/8] Checking Citrix Workspace uninstall requirement...' -ForegroundColor Cyan
if ($workspaceWantsInstall -and $canInstall) {
    $workspaceRebootBefore=@(Get-WorkspaceRebootIndicators)
    if ($workspaceRebootBefore.Count) {
        Write-Host "      [DIAG] Reboot already pending before removal: $($workspaceRebootBefore -join '; ')." -ForegroundColor Yellow
    }
}
if (-not $workspaceWantsInstall -or -not $canInstall) {
    Write-Host '      Uninstall skipped: no Workspace upgrade approved/required, downgrade prevented, or preflight failed.' -ForegroundColor Green
} elseif (-not $workspacePresent) {
    Write-Host '      No registered Workspace client detected; checking for residual Workspace MSI products.'
    try { $uninstallCode=Invoke-WorkspaceRemoval -VerifiedInstallerReady $false }
    catch { Write-Issue -Step '5/8 Workspace uninstall' -Message 'Residual MSI removal check failed; /CleanInstall will still be attempted.' -Failure $_ }
} else {
    try { $uninstallCode=Invoke-WorkspaceRemoval -VerifiedInstallerReady $workspaceReady }
    catch { Write-Issue -Step '5/8 Workspace uninstall' -Message 'Explicit removal encountered an error; /CleanInstall will still be attempted.' -Failure $_ }
}

Write-Host '[6/8] Installing Citrix Workspace with Teams VDI...' -ForegroundColor Cyan
if ($workspaceWantsInstall -and $canInstall) {
    # No successful uninstall is required. Retry preparing an unavailable installer,
    # and reverify a previously prepared installer immediately before execution.
    $stillVerified=$false
    if ($workspaceReady) {
        try { $stillVerified=Test-WorkspaceInstallerVerified -FilePath $NativeX64Path -ExpectedHash $workspaceVerifiedSha -Version $workspaceInstallVersion }
        catch { Write-Issue -Step '6/8 Citrix x64' -Message 'Could not reverify the prepared installer; retrying.' -Failure $_ }
    }
    if (-not $stillVerified) {
        Write-Host '      Retrying Workspace installer preparation after removal attempts...' -ForegroundColor Yellow
        try {
            if (-not $latestWorkspace) { $latestWorkspace=Get-WorkspacePublishedVersion }
            if ($latestWorkspace -and -not $workspacePublishedSha) { $workspacePublishedSha=Get-WorkspacePublishedSha256 }
        } catch {
            Write-Issue -Step '6/8 Citrix publications retry' -Message 'Could not refresh the current version/checksum.' -Failure $_
        }
        $workspaceReady=Initialize-WorkspaceWithFallback -SelectedVersion ([ref]$workspaceInstallVersion) -SelectedHash ([ref]$workspaceVerifiedSha) -Retry
    }
    if ($workspaceReady) {
        $installStarted=Get-Date
        try {
            if (-not (Wait-WorkspaceInstallerIdle -Seconds 60)) {
                throw 'Citrix installer workers did not exit after 60 seconds. Refusing to launch overlapping installers; restart and rerun.'
            }
            $pendingAfterRemoval=@(Get-WorkspaceRebootIndicators)
            $newRebootIndicators=@($pendingAfterRemoval | Where-Object { $_ -notin $workspaceRebootBefore })
            if ($uninstallCode -eq 3010 -or $newRebootIndicators.Count -or $pendingAfterRemoval -contains 'Citrix installer RunOnce continuation' -or $pendingAfterRemoval -contains 'Citrix pending file operations') {
                $workspaceRestartRequired=$true
            }
            if ($pendingAfterRemoval.Count -or $uninstallCode -eq 3010) {
                Write-Host "      [DIAG] Reboot indicators after removal: $($pendingAfterRemoval -join '; '); uninstall exit=$uninstallCode." -ForegroundColor Yellow
                Write-Host '      /CleanInstall will still be attempted once. App Protection may defer installation until a reboot.' -ForegroundColor Yellow
            }
            if (-not (Test-WorkspaceInstallerVerified -FilePath $NativeX64Path -ExpectedHash $workspaceVerifiedSha -Version $workspaceInstallVersion)) {
                throw 'Prepared installer failed final verification.'
            }
            $installStarted=Get-Date
            $workspaceInstallAttempted=$true
            $installCode=Invoke-CitrixInstaller -FilePath $NativeX64Path -Arguments '/silent /CleanInstall /InstallMSTeamsPlugin=Y' -Action 'Install'
            Write-Host "      Workspace installation requested Teams VDI plugin. Selected install release: $workspaceInstallVersion." -ForegroundColor Green
            if ($installCode -eq 3010) { $workspaceRestartRequired=$true }
            $workersIdle=Wait-WorkspaceInstallerIdle -Seconds 60
            if (-not $workersIdle) {
                $workspaceInstallFailed=$true
                Write-Issue -Step '6/8 Workspace install' -Severity 'ERROR' -Message 'Citrix setup workers still running; Zoom installation will be deferred until Workspace is verified.'
            }
            $nowReboot=@(Get-WorkspaceRebootIndicators)
            if (@($nowReboot | Where-Object { $_ -notin $workspaceRebootBefore }).Count -gt 0 -or $nowReboot -contains 'Citrix installer RunOnce continuation' -or $nowReboot -contains 'Citrix pending file operations') {
                $workspaceRestartRequired=$true
            }
            if ($workspaceRestartRequired) {
                Write-Issue -Step '6/8 Workspace restart' -Message 'A reboot may be needed for Workspace registration or App Protection to finish. No automatic reboot will be initiated.'
            } elseif ($workersIdle -and (Get-CitrixInventory).WorkspaceVersion) {
                try { Remove-StaleInstallers -WorkspaceVersion $workspaceInstallVersion -ZoomVersion $null }
                catch { Write-Issue -Step '6/8 Cache cleanup' -Message 'Workspace installed; older installer cleanup failed.' -Failure $_ }
            }
        } catch {
            $workspaceInstallFailed=$true
            Write-Issue -Step '6/8 Workspace install' -Severity 'ERROR' -Message 'Clean installation did not complete; recovery media retained for re-verification.' -Failure $_
            $nowReboot=@(Get-WorkspaceRebootIndicators)
            if ($nowReboot.Count) {
                Write-Host "      [DIAG] Pending reboot indicators: $($nowReboot -join '; ')." -ForegroundColor Yellow
            }
            if ($uninstallCode -eq 3010 -or $nowReboot.Count -or $_.Exception.Message -match '0x80004005') {
                Write-Host '      [RECOVERY] Reboot when authorized, then check whether Workspace registered. If still missing, rerun from an elevated session. Citrix App Protection can require a reboot even after an uninstall exit of 0.' -ForegroundColor Yellow
            }
            if ($workspaceInstallAttempted) { Show-WorkspaceSetupErrors -Since $installStarted }
            Write-Host "      [RECOVERY] Retained installer: $NativeX64Path (selected release $workspaceInstallVersion)." -ForegroundColor Yellow
        }
    } else {
        $workspaceInstallFailed=$true
        Write-Issue -Step '6/8 Workspace install' -Severity 'ERROR' -Message 'No verified current native x64 installer after retry; cannot execute /CleanInstall. Workspace may now be absent. Supply a trusted installer and rerun.'
    }
} else {
    Write-Host '      Workspace installation skipped: consent declined, downgrade prevented, or preflight failed.' -ForegroundColor Green
}

Write-Host '[7/8] Installing Zoom VDI Universal Plugin for Citrix...' -ForegroundColor Cyan
if (-not $zoomWantsInstall) {
    Write-Host '      Zoom installation skipped: plugin already current and reinstall consent declined/not required.' -ForegroundColor Green
} elseif (-not $zoomReady) {
    Write-Issue -Step '7/8 Zoom install' -Message "Zoom installer unavailable; skipped. $zoomDownloadError"
} elseif ($workspaceInstallFailed -or $workspaceRestartRequired) {
    Write-Issue -Step '7/8 Zoom install' -Message 'Zoom installation deferred until Workspace installation is complete and any required restart has occurred. No MSI launched.'
} else {
    try {
        $inventoryNow=Get-CitrixInventory
        if (-not $inventoryNow.WorkspaceVersion) {
            Write-Issue -Step '7/8 Zoom install' -Message 'Zoom installation deferred: Citrix Workspace is not registered. No MSI launched.'
        } else {
            $zoomLog=Join-Path (Split-Path -Parent $ZoomPath) ('ZoomVDIPluginInstall-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.log')
            $zoomArgs='/i "{0}" /qn /norestart CUSTOMINSTALL=2 INSTALLFORCITRIX=1 /L*v "{1}"' -f $ZoomPath,$zoomLog
            # A consented reinstall of an already-current Zoom plugin is a repair.
            if ($before.ZoomStatus -in @('CURRENT','NEWER THAN PUBLISHED')) {
                $zoomArgs += ' REINSTALL=ALL REINSTALLMODE=vomus'
            }
            $p=Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $zoomArgs -PassThru -ErrorAction Stop
            Wait-Process -InputObject $p -Timeout 1800 -ErrorAction Stop
            $p.Refresh()
            $zoomCode=$p.ExitCode
            if ($zoomCode -eq 1638) {
                $existing=Get-CitrixInventory
                if ((Get-ZoomStatus -Installed $existing.ZoomVDIVersion -Published $latestZoom) -notin @('CURRENT','NEWER THAN PUBLISHED')) {
                    throw 'Zoom MSI returned 1638; installed version does not meet published version.'
                }
                Write-Host '      Zoom MSI reports a current or newer version already installed.' -ForegroundColor Green
            } elseif ($null -eq $zoomCode -or $zoomCode -notin @(0,3010)) {
                throw "Zoom MSI failed: exit code $zoomCode"
            } else {
                Write-Host "      Zoom VDI MSI installation complete. Exit code: $zoomCode" -ForegroundColor Green
            }
        }
    } catch {
        Write-Issue -Step '7/8 Zoom install' -Severity 'ERROR' -Message "Zoom installation or prerequisite check failed (exit $zoomCode)." -Failure $_
        if ($zoomLog) { Show-ZoomMsiErrors -Log $zoomLog }
    }
}

Write-Host '[8/8] Post-installation verification...' -ForegroundColor Cyan
$after=$null
try {
    for ($attempt=1;$attempt -le 6;$attempt++) {
        $snap=Get-CitrixInventory
        if ($snap.WorkspaceVersion -and $snap.TeamsVDIVersion) { break }
        if ($attempt -lt 6) { Start-Sleep -Seconds 10 }
    }
    $after=Show-CitrixInventory '      Verified installed versions:'
} catch {
    Write-Issue -Step '8/8 Post-install inventory' -Severity 'ERROR' -Message 'Unable to verify installed versions.' -Failure $_
}

if ($after) {
    if (-not $after.WorkspaceVersion) {
        if ($workspaceInstallAttempted -and -not $workspaceInstallFailed) {
            Show-WorkspaceSetupErrors -Since $installStarted
        }
        if ($workspaceRestartRequired -and -not $workspaceInstallFailed -and $workspaceInstallAttempted) {
            Write-Issue -Step '8/8 Workspace' -Message 'Workspace is not registered yet. Installation may be deferred to reboot; verification is incomplete.'
        } else {
            Write-Issue -Step '8/8 Workspace' -Severity 'ERROR' -Message 'Workspace not registered after deployment.'
        }
    } elseif ($after.WorkspaceStatus -eq 'OUTDATED') {
        Write-Issue -Step '8/8 Workspace' -Message "Installed $($after.WorkspaceVersion) is below the advertised latest release $latestWorkspace; retry the upgrade when verified native x64 media is downloadable."
    }
    if (-not $after.TeamsVDIVersion) {
        Write-Issue -Step '8/8 Teams VDI' -Severity 'ERROR' -Message 'Teams VDI plugin not registered.'
    } elseif ($after.TeamsStatus -eq 'OUTDATED') {
        Write-Issue -Step '8/8 Teams VDI' -Message "Installed $($after.TeamsVDIVersion) is below published $latestTeams."
    }
    if (-not $after.ZoomVDIVersion) {
        Write-Issue -Step '8/8 Zoom VDI' -Message 'Zoom Universal Plugin not registered.'
    } elseif ($after.ZoomStatus -eq 'OUTDATED') {
        Write-Issue -Step '8/8 Zoom VDI' -Message "Installed $($after.ZoomVDIVersion) is below published $latestZoom."
    }
    if ($after.WorkspaceVersion -and $after.ZoomVDIVersion -and -not $after.ZoomCitrixRegistered) {
        Write-Issue -Step '8/8 Zoom Citrix registration' -Message 'Zoom installed, but Citrix virtual-channel integration was not detected. Optimization may be broken.'
        try { Show-ZoomIntegrationDiagnostics }
        catch { Write-Issue -Step '8/8 Zoom diagnostics' -Message 'Registry/file diagnostics failed.' -Failure $_ }
    }
}

if (3010 -in @($uninstallCode,$installCode,$zoomCode)) {
    Write-Host '      REBOOT REQUIRED (installer exit code 3010).' -ForegroundColor Yellow
} elseif ($workspaceRestartRequired) {
    Write-Host '      REBOOT MAY BE REQUIRED (new pending-reboot indicators after Workspace removal/install).' -ForegroundColor Yellow
}
$errors=@($script:Issues | Where-Object Severity -eq 'ERROR')
$warnings=@($script:Issues | Where-Object Severity -eq 'WARNING')
if ($errors.Count) {
    Write-Host "Deployment PARTIAL/FAILED: $($errors.Count) error(s), $($warnings.Count) warning(s)." -ForegroundColor Red
} elseif ($workspaceRestartRequired) {
    Write-Host "Deployment PENDING REBOOT/VERIFICATION: $($warnings.Count) warning(s). Restart when authorized and verify Workspace before reinstalling Zoom." -ForegroundColor Yellow
} elseif ($warnings.Count) {
    Write-Host "Deployment complete WITH WARNINGS: $($warnings.Count). Review warnings above." -ForegroundColor Yellow
} else {
    Write-Host 'Deployment complete. No errors or warnings detected.' -ForegroundColor Green
}
# No exit command: retain console output for interactive execution.
