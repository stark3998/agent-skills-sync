<#
.SYNOPSIS
  Read-only health and crash diagnostics for a Windows machine / Azure Windows VM.

.DESCRIPTION
  Collects and correlates evidence for: unexpected reboots/hangs/BSODs, memory and disk pressure,
  RDP disconnects and brute-force attempts, Docker Desktop / WSL start failures (including
  NUL-byte config corruption after unclean shutdowns), and - when running on Azure - Resource Health
  history (degraded host, unplanned unavailability), Activity Log restarts and NSG internet exposure.

  Makes NO changes. Writes report.md and data.json to -OutDir and prints a short summary.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Invoke-VmDiagnostics.ps1 -Days 14
#>
[CmdletBinding()]
param(
    [int]$Days = 14,
    [string]$OutDir = (Join-Path $env:TEMP ("vm-diagnostics-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))),
    [switch]$SkipAzure,
    [switch]$SkipDocker,
    [switch]$SkipSecurity
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'DockerCorruption.ps1')

$since    = (Get-Date).AddDays(-$Days)
$isAdmin  = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$findings = New-Object System.Collections.Generic.List[object]
$timeline = New-Object System.Collections.Generic.List[object]
$data     = [ordered]@{ GeneratedAt = (Get-Date).ToString('s'); Days = $Days; IsAdmin = $isAdmin }
$sevOrder = @{ Critical = 0; High = 1; Medium = 2; Low = 3; Info = 4 }

#region helpers
function Add-Finding([string]$Severity, [string]$Area, [string]$Title, [string[]]$Evidence, [string]$Recommendation) {
    $findings.Add([pscustomobject]@{ Severity = $Severity; Area = $Area; Title = $Title; Evidence = @($Evidence); Recommendation = $Recommendation })
}
function Add-Timeline($Time, [string]$Source, [string]$Text) {
    if ($Time) { $timeline.Add([pscustomobject]@{ Time = [datetime]$Time; Source = $Source; Event = $Text }) }
}
function Get-FirstLine([string]$Text, [int]$Max = 180) {
    if (-not $Text) { return '' }
    $l = ((($Text -split "`r?`n")[0]) -replace '\s+', ' ').Trim()
    if ($l.Length -gt $Max) { $l.Substring(0, $Max) + '...' } else { $l }
}
function Get-Events([hashtable]$Filter, [int]$Max = 5000) {
    try { @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction Stop) } catch { @() }
}
function Invoke-Native([string]$File, [string]$ArgumentList, [int]$TimeoutSec = 20) {
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $File; $psi.Arguments = $ArgumentList
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            try { $p.Kill() } catch {}
            return [pscustomobject]@{ ExitCode = -1; Out = ''; Err = "timed out after ${TimeoutSec}s"; TimedOut = $true }
        }
        [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $o.Result; Err = $e.Result; TimedOut = $false }
    } catch { [pscustomobject]@{ ExitCode = -2; Out = ''; Err = $_.Exception.Message; TimedOut = $false } }
}
function Invoke-AzJson([string[]]$AzArgs) {
    $raw = & az @AzArgs -o json --only-show-errors 2>$null | Out-String
    if ($LASTEXITCODE -ne 0 -or -not $raw.Trim()) { return $null }
    try { $raw | ConvertFrom-Json } catch { $null }
}
function Format-Hex([long]$Code) { if ($Code -ge 2147483648) { '0x{0:X8}' -f $Code } else { "$Code" } }
function Write-Step([string]$Msg) { Write-Host "[vm-diag] $Msg" -ForegroundColor Cyan }
#endregion

#region system
function Test-SystemHealth {
    Write-Step 'System, memory, disk'
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $ramGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $commitPct = [math]::Round(100 * (1 - $os.FreeVirtualMemory / $os.TotalVirtualMemorySize))
    $top = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 8 |
        ForEach-Object { '{0} ({1} MB)' -f $_.ProcessName, [math]::Round($_.WorkingSet64 / 1MB) }
    $disks = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        [pscustomobject]@{ Drive = $_.DeviceID; SizeGB = [math]::Round($_.Size / 1GB, 1); FreeGB = [math]::Round($_.FreeSpace / 1GB, 1); FreePct = [math]::Round(100 * $_.FreeSpace / $_.Size) }
    }
    $data.System = [ordered]@{
        Computer = $env:COMPUTERNAME; OS = "$($os.Caption) $($os.Version)"; Model = "$($cs.Manufacturer) $($cs.Model)"
        LastBoot = $os.LastBootUpTime.ToString('s'); UptimeHours = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1)
        RamGB = $ramGB; FreeRamGB = $freeGB; CommitUsedPct = $commitPct; TopProcesses = $top; Disks = $disks
        PageFiles = @(Get-CimInstance Win32_PageFileUsage | ForEach-Object { "$($_.Name) $($_.AllocatedBaseSize)MB peak $($_.PeakUsage)MB" })
    }
    if ($freeGB -lt 1) {
        Add-Finding 'High' 'Memory' "Very low free RAM ($freeGB GB of $ramGB GB)" (@("Commit used: $commitPct%") + $top) 'Close heavy apps; cap WSL/Docker memory in %USERPROFILE%\.wslconfig ([wsl2] memory=6GB); consider a larger VM size.'
    } elseif ($freeGB / $ramGB -lt 0.1) {
        Add-Finding 'Medium' 'Memory' "Low free RAM ($freeGB GB of $ramGB GB)" $top 'Monitor memory; cap WSL/Docker memory if they dominate.'
    }
    foreach ($d in $disks) {
        if ($d.FreePct -lt 5) { Add-Finding 'High' 'Disk' "Drive $($d.Drive) almost full ($($d.FreeGB) GB free, $($d.FreePct)%)" @() 'Free space: docker system prune, compact docker_data.vhdx, clear temp files.' }
        elseif ($d.FreePct -lt 10) { Add-Finding 'Medium' 'Disk' "Drive $($d.Drive) low on space ($($d.FreeGB) GB free, $($d.FreePct)%)" @() 'Free space before it causes write failures/corruption.' }
    }
}
#endregion

#region reboots / crashes
function Test-ShutdownsAndCrashes {
    Write-Step 'Unexpected shutdowns, bugchecks, restarts'
    $ev = Get-Events @{ LogName = 'System'; Id = 41, 6008, 1074, 1001; StartTime = $since }
    $unclean = @(); $planned = @(); $bugchecks = @()
    foreach ($e in $ev) {
        switch ($e.Id) {
            41 {
                $bc = [long]$e.Properties[0].Value
                $unclean += [pscustomobject]@{ Time = $e.TimeCreated; Bugcheck = $bc; PowerButton = [long]$e.Properties[4].Value }
                Add-Timeline $e.TimeCreated 'Kernel-Power 41' ("Rebooted without clean shutdown (BugcheckCode=$(Format-Hex $bc))")
            }
            6008 { Add-Timeline $e.TimeCreated 'EventLog 6008' (Get-FirstLine $e.Message) }
            1074 {
                $proc = Split-Path ([string]$e.Properties[0].Value) -Leaf
                $planned += [pscustomobject]@{ Time = $e.TimeCreated; Process = $proc; Reason = [string]$e.Properties[2].Value; Type = [string]$e.Properties[4].Value }
                Add-Timeline $e.TimeCreated 'User32 1074' "Planned $([string]$e.Properties[4].Value) by $proc ($([string]$e.Properties[2].Value))"
            }
            1001 {
                if ($e.ProviderName -match 'WER-SystemErrorReporting|BugCheck') {
                    $bugchecks += $e
                    Add-Timeline $e.TimeCreated 'BugCheck 1001' (Get-FirstLine $e.Message 250)
                }
            }
        }
    }

    # For each unclean reboot, find the boot start and the last event logged before it (last sign of life).
    $crashContext = foreach ($u in $unclean) {
        $boot = Get-Events @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12; StartTime = $u.Time.AddMinutes(-10); EndTime = $u.Time.AddSeconds(5) } 5 |
            Sort-Object TimeCreated | Select-Object -Last 1
        $bootTime = if ($boot) { $boot.TimeCreated } else { $u.Time.AddMinutes(-1) }
        $last = Get-Events @{ LogName = 'System'; StartTime = $bootTime.AddDays(-14); EndTime = $bootTime.AddSeconds(-1) } 1 | Select-Object -First 1
        $pre = @()
        if ($last) {
            $pre = Get-Events @{ LogName = 'System', 'Application'; StartTime = $last.TimeCreated.AddMinutes(-30); EndTime = $last.TimeCreated.AddSeconds(1); Level = 1, 2, 3 } 15 |
                ForEach-Object { '{0:yyyy-MM-dd HH:mm:ss} {1} {2}: {3}' -f $_.TimeCreated, $_.Id, $_.ProviderName, (Get-FirstLine $_.Message 140) }
            Add-Timeline $last.TimeCreated 'Last sign of life' "Last event before unclean reboot: $($last.ProviderName) $($last.Id)"
        }
        [pscustomobject]@{
            RebootDetected = $u.Time.ToString('s'); Bugcheck = Format-Hex $u.Bugcheck
            LastSignOfLife = if ($last) { $last.TimeCreated.ToString('s') } else { $null }
            DownMinutes    = if ($last) { [math]::Round(($bootTime - $last.TimeCreated).TotalMinutes) } else { $null }
            WarningsBefore = @($pre)
        }
    }

    $dumps = @()
    $dumps += Get-ChildItem C:\Windows\Minidump -File -ErrorAction SilentlyContinue | Where-Object LastWriteTime -gt $since | ForEach-Object { "$($_.FullName) ($($_.LastWriteTime))" }
    $md = Get-Item C:\Windows\MEMORY.DMP -ErrorAction SilentlyContinue
    if ($md -and $md.LastWriteTime -gt $since) { $dumps += "$($md.FullName) ($($md.LastWriteTime))" }
    $cc = Get-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl -ErrorAction SilentlyContinue

    $data.Shutdowns = [ordered]@{
        UncleanCount = $unclean.Count; Unclean = $crashContext; Planned = $planned; Dumps = $dumps
        CrashDumpEnabled = $cc.CrashDumpEnabled; AutoReboot = $cc.AutoReboot
    }

    $withBugcheck = @($unclean | Where-Object { $_.Bugcheck -ne 0 })
    if ($withBugcheck.Count -gt 0 -or $bugchecks.Count -gt 0) {
        Add-Finding 'High' 'Crash' "$([math]::Max($withBugcheck.Count, $bugchecks.Count)) blue-screen crash(es) (bugcheck) in $Days days" (@($withBugcheck | ForEach-Object { "$($_.Time): BugcheckCode $(Format-Hex $_.Bugcheck)" }) + $dumps) 'Analyze dumps (WinDbg: !analyze -v) to identify the faulting driver; update/rollback that driver.'
    }
    $hangs = @($unclean | Where-Object { $_.Bugcheck -eq 0 })
    if ($hangs.Count -gt 0) {
        $ev2 = @($crashContext | Where-Object { $_.Bugcheck -eq '0' } | ForEach-Object { "Reboot $($_.RebootDetected); last sign of life $($_.LastSignOfLife); down ~$($_.DownMinutes) min" })
        if ($dumps.Count -eq 0) { $ev2 += 'No crash dumps written -> OS did not bugcheck (hard hang, power loss, or forced reset).' }
        Add-Finding 'High' 'Crash' "$($hangs.Count) unclean reboot(s) with no bugcheck (freeze / hard reset) in $Days days" $ev2 'On Azure: check Resource Health for degraded host / unplanned unavailability (see Azure findings) and redeploy if the host is degraded. On physical: check power, thermals, firmware.'
    }
    $wu = @($planned | Where-Object { $_.Process -match 'MoUsoCoreWorker|TrustedInstaller|usoclient|wuauclt' })
    if ($wu.Count -gt 0) {
        Add-Finding 'Info' 'Updates' "$($wu.Count) planned restart(s) by Windows Update (benign)" ($wu | ForEach-Object { "$($_.Time) $($_.Process)" }) 'Set Active Hours / maintenance window if restarts are disruptive.'
    }
    if ($cc -and $cc.CrashDumpEnabled -eq 0) {
        Add-Finding 'Low' 'Crash' 'Crash dumps are disabled' @() 'Enable at least small memory dumps (System Properties > Startup and Recovery) so future bugchecks can be diagnosed.'
    }
}

function Test-ResourceExhaustion {
    Write-Step 'Low-memory, disk and app crash events'
    $ex = Get-Events @{ LogName = 'System'; Id = 2004; StartTime = $since.AddDays(-60) } 50 |
        Where-Object { $_.ProviderName -match 'Resource-Exhaustion' -and $_.Message -match 'low virtual memory' }
    if ($ex.Count -gt 0) {
        $lines = $ex | Select-Object -First 8 | ForEach-Object {
            $m = ($_.Message -replace '\s+', ' ')
            $consumers = [regex]::Matches($m, '(\S+\.exe) \(\d+\) consumed (\d+) bytes') | ForEach-Object { '{0}={1}GB' -f $_.Groups[1].Value, [math]::Round([double]$_.Groups[2].Value / 1GB, 1) }
            "$($_.TimeCreated): $($consumers -join ', ')"
        }
        $recent = @($ex | Where-Object TimeCreated -gt $since).Count
        $sev = if ($recent -gt 0) { 'High' } else { 'Low' }
        Add-Finding $sev 'Memory' "$($ex.Count) low-virtual-memory event(s) (2004) in last $($Days + 60) days ($recent in last $Days days)" $lines 'Cap WSL/Docker memory (.wslconfig memory=), restart leaking processes, or enlarge pagefile / VM size.'
        foreach ($e in $ex) { if ($e.TimeCreated -gt $since) { Add-Timeline $e.TimeCreated 'Resource-Exhaustion 2004' 'Low virtual memory' } }
    }

    $sys = Get-Events @{ LogName = 'System'; Level = 1, 2, 3; StartTime = $since } 20000
    $disk = @($sys | Where-Object { $_.ProviderName -match '^(disk|Ntfs|Microsoft-Windows-Ntfs|storvsc|stornvme|volmgr|iaStor.*)$' })
    if ($disk.Count -gt 0) {
        Add-Finding 'High' 'Disk' "$($disk.Count) storage/filesystem warnings or errors" ($disk | Group-Object ProviderName, Id | Sort-Object Count -Descending | Select-Object -First 6 | ForEach-Object { "$($_.Count) x $($_.Name): $(Get-FirstLine $_.Group[0].Message 120)" }) 'Run chkdsk /scan; on Azure check disk throttling/IOPS metrics; on physical check SMART.'
    }
    $data.TopSystemErrors = @($sys | Where-Object Level -le 2 | Group-Object ProviderName, Id | Sort-Object Count -Descending | Select-Object -First 15 |
        ForEach-Object { "$($_.Count) x $($_.Name): $(Get-FirstLine $_.Group[0].Message 130)" })

    $app = Get-Events @{ LogName = 'Application'; Id = 1000, 1002; StartTime = $since } 2000 | Where-Object { $_.ProviderName -match 'Application (Error|Hang)' }
    if ($app.Count -gt 0) {
        $grp = $app | Group-Object { [string]$_.Properties[0].Value } | Sort-Object Count -Descending | Select-Object -First 8
        $data.AppCrashes = @($grp | ForEach-Object { "$($_.Count) x $($_.Name)" })
        $heavy = @($grp | Where-Object Count -ge 5)
        if ($heavy.Count -gt 0) { Add-Finding 'Medium' 'Apps' 'Applications crashing/hanging repeatedly' ($heavy | ForEach-Object { "$($_.Count) x $($_.Name)" }) 'Update/reinstall the listed apps; check Application log Event 1000 for faulting module.' }
    }
}
#endregion

#region RDP & security
$rdpReasons = @{
    '0' = 'No additional info'; '5' = 'Replaced by new connection (reconnect)'; '11' = 'User initiated disconnect'; '12' = 'User logoff'
    '0x80070040' = 'Network name no longer available (network drop)'; '0x80004004' = 'Operation aborted (client closed/aborted)'
    '0x80070079' = 'Semaphore timeout (network timeout)'; '0x80072746' = 'Connection reset by peer (WSAECONNRESET)'
}
$networkDropCodes = '0x80070040', '0x80070079', '0x80072746'

function Test-RdpAndSecurity {
    Write-Step 'RDP disconnects and logon security'
    $lsm = Get-Events @{ LogName = 'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational'; Id = 40; StartTime = $since } 5000
    $reasons = $lsm | ForEach-Object { Format-Hex ([long]$_.Properties[1].Value) } | Group-Object | Sort-Object Count -Descending |
        ForEach-Object { $d = $rdpReasons[$_.Name]; [pscustomobject]@{ Code = $_.Name; Count = $_.Count; Meaning = $(if ($d) { $d } else { 'unknown' }) } }
    $core = Get-Events @{ LogName = 'Microsoft-Windows-RemoteDesktopServices-RdpCoreTS/Operational'; Level = 2, 3; StartTime = $since } 10000
    $coreGrp = $core | Group-Object Id | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { "$($_.Count) x $($_.Name): $(Get-FirstLine $_.Group[0].Message 130)" }
    $tcpErr = @($core | Where-Object { $_.Id -in 142, 143, 226 }).Count
    $netDrops = ($reasons | Where-Object { $networkDropCodes -contains $_.Code } | Measure-Object Count -Sum).Sum
    $rdpCfg = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction SilentlyContinue
    $data.Rdp = [ordered]@{ DisconnectReasons = @($reasons); RdpCoreTSTop = @($coreGrp); Port = $rdpCfg.PortNumber; NLA = $rdpCfg.UserAuthentication; SecurityLayer = $rdpCfg.SecurityLayer }

    if ($netDrops -ge 5 -or $tcpErr -ge 20) {
        Add-Finding 'Medium' 'RDP' "Frequent network-level RDP drops ($netDrops session drops, $tcpErr RdpCoreTS socket errors)" (@($reasons | ForEach-Object { "$($_.Count) x $($_.Code) $($_.Meaning)" }) + $coreGrp) 'Check client network/VPN stability; if RDP is internet-exposed, brute-force load also degrades the listener (see security findings). Prefer Bastion/JIT.'
    }
    if ($rdpCfg -and $rdpCfg.UserAuthentication -ne 1) {
        Add-Finding 'High' 'Security' 'RDP Network Level Authentication (NLA) is disabled' @() 'Enable NLA (UserAuthentication=1).'
    }

    if ($SkipSecurity) { return }
    if (-not $isAdmin) {
        Add-Finding 'Info' 'Security' 'Security log skipped (not elevated)' @() 'Re-run elevated to analyse failed/successful logons.'
        return
    }
    $secLog = Get-WinEvent -ListLog Security
    $oldest = (Get-WinEvent -LogName Security -Oldest -MaxEvents 1 -ErrorAction SilentlyContinue).TimeCreated
    $fail = Get-Events @{ LogName = 'Security'; Id = 4625; StartTime = $since } 100000
    $byIp = $fail | ForEach-Object { [pscustomobject]@{ IP = [string]$_.Properties[19].Value; User = [string]$_.Properties[5].Value } } | Group-Object IP | Sort-Object Count -Descending
    $perDay = $fail | Group-Object { $_.TimeCreated.ToString('yyyy-MM-dd') } | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Count)" }
    $ok = Get-Events @{ LogName = 'Security'; Id = 4624; StartTime = $since } 50000 | ForEach-Object {
        $lt = [string]$_.Properties[8].Value; $ip = [string]$_.Properties[18].Value
        if ($lt -in '3', '10' -and $ip -notin '-', '', '::1', '127.0.0.1') { [pscustomobject]@{ Time = $_.TimeCreated; IP = $ip; User = "$($_.Properties[6].Value)\$($_.Properties[5].Value)"; Type = $lt } }
    } | Group-Object IP, User | ForEach-Object { "$($_.Count) x $($_.Name) (last $((($_.Group | Sort-Object Time)[-1]).Time))" }
    $lockouts = Get-Events @{ LogName = 'Security'; Id = 4740; StartTime = $since } 1000 | ForEach-Object { [string]$_.Properties[0].Value } | Group-Object | ForEach-Object { "$($_.Count) x $($_.Name)" }
    $myUser = $env:USERNAME
    $targetingMe = @($fail | Where-Object { [string]$_.Properties[5].Value -eq $myUser }).Count

    $data.Security = [ordered]@{
        SecurityLogMaxMB = [math]::Round($secLog.MaximumSizeInBytes / 1MB); OldestSecurityEvent = $oldest
        FailedLogons = $fail.Count; FailedPerDay = @($perDay)
        TopFailedSources = @($byIp | Select-Object -First 10 | ForEach-Object { "$($_.Count) x $($_.Name) users: $((($_.Group.User | Select-Object -Unique -First 5) -join ','))" })
        RemoteLogonsSucceeded = @($ok); Lockouts = @($lockouts); FailedAgainstCurrentUser = $targetingMe
    }
    $spanDays = if ($oldest -and $oldest -gt $since) { [math]::Max(((Get-Date) - $oldest).TotalDays, 0.1) } else { $Days }
    $rate = [math]::Round($fail.Count / $spanDays)
    if ($rate -ge 500) {
        Add-Finding 'High' 'Security' "RDP brute-force attack: $($fail.Count) failed logons (~$rate/day) from $($byIp.Count) sources" (@($data.Security.TopFailedSources | Select-Object -First 6) + "Successful remote logons: $(@($ok) -join '; ')" + "Failed attempts against '$myUser': $targetingMe") 'Remove internet-wide 3389 exposure: Azure Bastion or Just-In-Time access, or restrict the NSG/firewall source to known IPs. Keep NLA on and strong passwords; verify successful logon IPs are yours.'
    } elseif ($rate -ge 20) {
        Add-Finding 'Medium' 'Security' "Elevated failed logons ($($fail.Count), ~$rate/day)" @($data.Security.TopFailedSources | Select-Object -First 5) 'Restrict RDP exposure.'
    }
    if ($oldest -and $oldest -gt $since) {
        Add-Finding 'Low' 'Security' "Security log only retains $([math]::Round(((Get-Date) - $oldest).TotalDays, 1)) days (max $([math]::Round($secLog.MaximumSizeInBytes / 1MB)) MB)" @() 'Increase size: wevtutil sl Security /ms:268435456 (256 MB) so incidents can be investigated.'
    }
}
#endregion

#region docker / wsl
function Test-DockerAndWsl {
    $exe = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
    $wslCfgPath = Join-Path $env:USERPROFILE '.wslconfig'
    # [IO.File] instead of Get-Content: PS 5.1 Get-Content strings carry PSProvider/PSDrive note
    # properties that make ConvertTo-Json explode (OutOfMemoryException).
    $wslCfg = if (Test-Path $wslCfgPath) { [IO.File]::ReadAllText($wslCfgPath) } else { $null }
    $env:WSL_UTF8 = '1'
    $wslList = (Invoke-Native 'wsl.exe' '-l -v' 15).Out
    $wslStatus = (Invoke-Native 'wsl.exe' '--status' 15).Out
    $data.Wsl = [ordered]@{ List = $wslList; Status = $wslStatus; WslConfig = $wslCfg }

    $ramGB = $data.System.RamGB
    if ($ramGB -and $ramGB -le 32 -and ($null -eq $wslCfg -or $wslCfg -notmatch '(?im)^\s*memory\s*=')) {
        Add-Finding 'Low' 'Memory' 'WSL2/Docker memory is not capped (.wslconfig has no memory=)' @("WSL2 may use up to 50% of $ramGB GB RAM.") "Add under [wsl2] in $wslCfgPath : memory=6GB (then wsl --shutdown)."
    }

    if ($SkipDocker -or -not (Test-Path $exe)) { return }
    Write-Step 'Docker Desktop'
    $ver = (Get-Item $exe).VersionInfo.ProductVersion
    $procs = Get-Process | Where-Object { $_.ProcessName -match '^(Docker Desktop|com\.docker\..*|vpnkit|docker-sandbox)$' } | ForEach-Object { "$($_.ProcessName) ($($_.Id))" }
    $svc = Get-Service com.docker.service -ErrorAction SilentlyContinue
    $engine = Invoke-Native 'docker' 'version --format "{{.Server.Version}}"' 20
    $engineUp = ($engine.ExitCode -eq 0 -and $engine.Out.Trim())

    $logDir = Join-Path $env:LOCALAPPDATA 'Docker\log\host'
    $backendLog = Join-Path $logDir 'com.docker.backend.exe.log'
    $crashes = @(); $errors = @()
    if (Test-Path $backendLog) {
        $sinceUtc = $since.ToUniversalTime()
        foreach ($raw in (Get-Content $backendLog -Tail 30000 -ErrorAction SilentlyContinue)) {
            $line = [string]$raw.ToString()
            if ($line.Length -lt 21 -or $line[0] -ne '[') { continue }
            $ts = [datetime]::MinValue
            if (-not [datetime]::TryParse($line.Substring(1, 19), [ref]$ts)) { continue }
            if ($ts -lt $sinceUtc) { continue }
            if ($line -match 'backend crashed|panic:|fatal') { $crashes += $line }
            elseif ($line -match '\]\[E\]') { $errors += $line }
        }
    }
    $corrupt = @(Find-DockerCorruptFiles)
    $vhdx = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Docker\wsl') -Recurse -Filter *.vhdx -ErrorAction SilentlyContinue | ForEach-Object { "$($_.FullName) $([math]::Round($_.Length / 1GB, 1)) GB" }
    $autoStart = $null
    $settingsPath = Join-Path $env:APPDATA 'Docker\settings-store.json'
    if (Test-Path $settingsPath) { try { $autoStart = ([IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json).AutoStart } catch {} }

    $data.Docker = [ordered]@{
        Version = $ver; Processes = @($procs); Service = if ($svc) { "$($svc.Status)/$($svc.StartType)" } else { 'n/a' }
        EngineReachable = [bool]$engineUp; EngineVersion = $engine.Out.Trim(); EngineError = (Get-FirstLine $engine.Err 300)
        BackendCrashes = @($crashes | Select-Object -Last 5); RecentErrors = @($errors | Select-Object -Last 15)
        CorruptFiles = $corrupt; Vhdx = @($vhdx); AutoStart = $autoStart
    }
    foreach ($c in ($crashes | Select-Object -Last 5)) { Add-Timeline ([datetime]::Parse($c.Substring(1, 19)).ToLocalTime()) 'Docker backend' (Get-FirstLine ($c -replace '^\[[^\]]+\]\[[^\]]+\]\s*', '') 200) }

    if ($corrupt.Count -gt 0) {
        Add-Finding 'High' 'Docker' "$($corrupt.Count) Docker config/state file(s) corrupted (NUL bytes / invalid JSON) - backend cannot start" (@($corrupt | ForEach-Object { "$($_.Path) [$($_.Bytes) bytes, $($_.NullBytes) NUL, last write $($_.LastWrite)]" }) + @($crashes | Select-Object -Last 1 | ForEach-Object { Get-FirstLine $_ 300 })) "Typically caused by an unclean shutdown. Run scripts\Repair-DockerCorruptConfig.ps1 (backs up, removes, restarts Docker). Note: the crash message may name daemon.json even when other files are the corrupt ones. Re-login to Docker Hub afterwards if login-info.json was reset."
    }
    if (-not $engineUp) {
        $sev = if ($procs) { 'High' } else { 'Medium' }
        $state = if ($procs) { 'Docker Desktop processes are running but the engine is unreachable' } else { 'Docker Desktop is not running' }
        $ev = @("docker: $(Get-FirstLine $engine.Err 250)") + @($crashes | Select-Object -Last 2 | ForEach-Object { Get-FirstLine $_ 300 }) + "WSL: $(($wslList -replace '\s+', ' ').Trim())"
        $fix = 'Read the latest "backend crashed" line in com.docker.backend.exe.log; fix the named cause, then wsl --shutdown and restart Docker Desktop.'
        if (-not $procs -and $autoStart -eq $false -and $crashes.Count -eq 0 -and $corrupt.Count -eq 0) {
            $ev += 'AutoStart=false in settings-store.json and no backend crash recorded -> simply not started since last boot.'
            $fix = 'Start Docker Desktop; enable "Start Docker Desktop when you sign in" if it should survive reboots.'
        }
        Add-Finding $sev 'Docker' $state $ev $fix
    } elseif ($crashes.Count -gt 0 -and $corrupt.Count -eq 0) {
        Add-Finding 'Info' 'Docker' "Docker engine is up; $($crashes.Count) earlier backend crash(es) in window" @($crashes | Select-Object -Last 2 | ForEach-Object { Get-FirstLine $_ 250 }) 'No action unless it recurs.'
    }
    $netErr = @($errors | Where-Object { $_ -match 'context deadline exceeded|Client.Timeout|no such host|proxyconnect' }).Count
    if ($netErr -gt 0) {
        Add-Finding 'Low' 'Docker' "Docker backend has $netErr outbound network timeouts (updates/telemetry/hub)" @($errors | Where-Object { $_ -match 'deadline|Timeout|no such host|proxyconnect' } | Select-Object -Last 2 | ForEach-Object { Get-FirstLine $_ 220 }) 'Usually proxy/firewall egress; harmless unless pulls/login fail.'
    }
}
#endregion

#region azure
function Test-PortMatch($Spec, [int]$Port) {
    foreach ($s in @($Spec)) {
        if (-not $s) { continue }
        if ($s -eq '*') { return $true }
        if ($s -match '^(\d+)-(\d+)$') { if ($Port -ge [int]$Matches[1] -and $Port -le [int]$Matches[2]) { return $true } }
        elseif ($s -eq "$Port") { return $true }
    }
    $false
}

function Test-Azure {
    Write-Step 'Azure metadata (IMDS)'
    try { $imds = Invoke-RestMethod -Headers @{ Metadata = 'true' } -Uri 'http://169.254.169.254/metadata/instance?api-version=2021-02-01' -TimeoutSec 4 -ErrorAction Stop }
    catch { $data.Azure = 'Not an Azure VM (IMDS unreachable)'; return }
    $c = $imds.compute
    $vmId = "/subscriptions/$($c.subscriptionId)/resourceGroups/$($c.resourceGroupName)/providers/Microsoft.Compute/virtualMachines/$($c.name)"
    $pubIps = @($imds.network.interface | ForEach-Object { $_.ipv4.ipAddress } | ForEach-Object { $_.publicIpAddress } | Where-Object { $_ })
    $az = [ordered]@{ Name = $c.name; Size = $c.vmSize; Location = $c.location; Zone = $c.zone; ResourceGroup = $c.resourceGroupName; Subscription = $c.subscriptionId; ResourceId = $vmId; PublicIPs = $pubIps; Priority = $c.priority }
    $data.Azure = $az

    try {
        $se = Invoke-RestMethod -Headers @{ Metadata = 'true' } -Uri 'http://169.254.169.254/metadata/scheduledevents?api-version=2020-07-01' -TimeoutSec 4 -ErrorAction Stop
        $az.ScheduledEvents = @($se.Events)
        if (@($se.Events).Count -gt 0) {
            Add-Finding 'High' 'Azure' "$(@($se.Events).Count) pending Azure scheduled event(s)" ($se.Events | ForEach-Object { "$($_.EventType) $($_.EventStatus) NotBefore=$($_.NotBefore) $($_.Description)" }) 'Save work; the platform will act at NotBefore. Consider redeploy if a host issue is indicated.'
        }
    } catch { $az.ScheduledEvents = 'unavailable' }

    if ($SkipAzure) { return }
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        Add-Finding 'Info' 'Azure' 'Azure CLI not found - Resource Health / NSG checks skipped' @() 'Install Azure CLI and az login, then re-run.'
        return
    }
    $acct = Invoke-AzJson @('account', 'show')
    if (-not $acct) {
        Add-Finding 'Info' 'Azure' 'Azure CLI not logged in - Resource Health / NSG checks skipped' @() "Run: az login; az account set -s $($c.subscriptionId)"
        return
    }
    $sub = @('--subscription', $c.subscriptionId)

    Write-Step 'Azure Resource Health history'
    $healthDays = [math]::Max($Days, 30)
    $rh = Invoke-AzJson (@('rest', '--method', 'get', '--url', "https://management.azure.com$vmId/providers/Microsoft.ResourceHealth/availabilityStatuses?api-version=2023-10-01-preview"))
    $hist = @()
    if ($rh) {
        foreach ($v in $rh.value) {
            $p = $v.properties
            $t = if ($p.occuredTime) { $p.occuredTime } else { $p.occurredTime }
            if (-not $t) { continue }
            $tl = ([datetime]$t).ToLocalTime()
            if ($tl -lt (Get-Date).AddDays(-$healthDays)) { continue }
            $hist += [pscustomobject]@{ Time = $tl; State = $p.availabilityState; ReasonType = $p.reasonType; Title = $p.title; Summary = $p.summary }
            if ($p.title -ne 'Available') { Add-Timeline $tl 'Azure Resource Health' "$($p.availabilityState) / $($p.reasonType): $($p.title)" }
        }
    }
    $az.ResourceHealth = $hist
    $degraded = @($hist | Where-Object { $_.Title -match 'Degraded' -or $_.Summary -match 'Physical Host .* degraded' })
    $unplanned = @($hist | Where-Object { $_.ReasonType -eq 'Unplanned' -and $_.State -eq 'Unavailable' })
    if ($degraded.Count -gt 0) {
        $deadline = ([regex]::Match(($degraded[0].Summary), 'before ([^.]+?UTC)')).Groups[1].Value
        Add-Finding 'Critical' 'Azure' "Azure flagged the VM's physical host as degraded $($degraded.Count) time(s) in $healthDays days" (@($degraded | ForEach-Object { "$($_.Time): $($_.Summary)" } | Select-Object -First 4)) "Redeploy the VM to a healthy host$(if ($deadline) { " before $deadline" }): az vm redeploy -g $($c.resourceGroupName) -n $($c.name)  (restarts VM; temp D: disk is wiped; dynamic public IP may change)."
    }
    if ($unplanned.Count -gt 0) {
        Add-Finding 'High' 'Azure' "$($unplanned.Count) unplanned platform unavailability event(s)" ($unplanned | ForEach-Object { "$($_.Time): $($_.Summary)" }) 'Correlates with in-guest freezes/unclean reboots. If repeated, redeploy; if persistent, open an Azure support case with the timestamps.'
    }

    Write-Step 'Azure Activity Log'
    $act = Invoke-AzJson (@('monitor', 'activity-log', 'list', '--resource-id', $vmId, '--offset', "$($Days)d") + $sub)
    $ops = @($act | Where-Object { $_.status.value -in 'Succeeded', 'Failed', 'Active' -and $_.operationName.localizedValue -match 'Restart|Redeploy|Deallocate|Start|Power Off|Health Event|Reimage|Resize' } |
        ForEach-Object { [pscustomobject]@{ Time = ([datetime]$_.eventTimestamp).ToLocalTime(); Op = $_.operationName.localizedValue; Status = $_.status.value; Caller = $_.caller } })
    $az.ActivityLog = $ops
    foreach ($o in $ops) { if ($o.Op -notmatch 'Health Event') { Add-Timeline $o.Time 'Azure Activity Log' "$($o.Op) $($o.Status) by $($o.Caller)" } }
    $userRestarts = @($ops | Where-Object { $_.Op -match 'Restart' -and $_.Status -eq 'Succeeded' -and $_.Caller -match '@' })
    if ($userRestarts.Count -ge 2) {
        Add-Finding 'Info' 'Azure' "$($userRestarts.Count) portal/CLI restarts by users in $Days days (recovery from freezes)" ($userRestarts | ForEach-Object { "$($_.Time) by $($_.Caller)" }) 'Each manual restart after a hang produces an unclean-shutdown record in-guest; treat these as symptoms.'
    }

    Write-Step 'Azure NSG exposure'
    $vm = Invoke-AzJson (@('vm', 'show', '-g', $c.resourceGroupName, '-n', $c.name) + $sub)
    $exposed = @()
    $nsgIds = @()
    foreach ($nicRef in @($vm.networkProfile.networkInterfaces)) {
        $nic = Invoke-AzJson (@('network', 'nic', 'show', '--ids', $nicRef.id))
        if (-not $nic) { continue }
        $az.AcceleratedNetworking = $nic.enableAcceleratedNetworking
        if ($nic.networkSecurityGroup.id) { $nsgIds += $nic.networkSecurityGroup.id }
        foreach ($ipc in @($nic.ipConfigurations)) {
            $subnet = Invoke-AzJson (@('network', 'vnet', 'subnet', 'show', '--ids', $ipc.subnet.id))
            if ($subnet.networkSecurityGroup.id) { $nsgIds += $subnet.networkSecurityGroup.id }
        }
    }
    foreach ($nsgId in ($nsgIds | Select-Object -Unique)) {
        $nsg = Invoke-AzJson (@('network', 'nsg', 'show', '--ids', $nsgId))
        foreach ($r in @($nsg.securityRules)) {
            if ($r.direction -ne 'Inbound' -or $r.access -ne 'Allow') { continue }
            $srcs = @($r.sourceAddressPrefix) + @($r.sourceAddressPrefixes) | Where-Object { $_ }
            if (-not ($srcs | Where-Object { $_ -in '*', 'Internet', '0.0.0.0/0', 'Any' })) { continue }
            foreach ($port in 3389, 22, 5985, 5986) {
                if (Test-PortMatch (@($r.destinationPortRange) + @($r.destinationPortRanges)) $port) {
                    $exposed += "NSG $($nsg.name) rule '$($r.name)' (prio $($r.priority)) allows port $port from $($srcs -join ',')"
                }
            }
        }
    }
    $az.NsgExposure = $exposed
    if ($exposed.Count -gt 0) {
        Add-Finding 'High' 'Security' 'Management ports open to the entire internet' (@($exposed) + "Public IPs: $($pubIps -join ', ')") 'Use Azure Bastion or Defender for Cloud Just-In-Time VM access, or restrict the rule source to your IP(s). Confirm before changing - a wrong rule can lock you out.'
    }
}
#endregion

#region correlation & report
function Add-Correlations {
    $hangs = @($data.Shutdowns.Unclean | Where-Object { $_.Bugcheck -eq '0' })
    $azh = @()
    if ($data.Azure -is [System.Collections.IDictionary] -and $data.Azure.ResourceHealth) { $azh = @($data.Azure.ResourceHealth | Where-Object { $_.Title -ne 'Available' }) }
    $causes = @()
    if ($hangs.Count -gt 0 -and ($azh | Where-Object { $_.ReasonType -eq 'Unplanned' -or $_.Title -match 'Degraded' })) {
        $causes += 'VM freezes / unclean reboots coincide with Azure host degradation or unplanned unavailability -> platform (host) issue, not the guest OS. Redeploy.'
    }
    if ($hangs.Count -gt 0 -and $data.Docker -and @($data.Docker.CorruptFiles).Count -gt 0) {
        $causes += 'Unclean shutdowns left Docker files NUL-filled -> Docker backend crashes on start. Repair Docker files (and fix the underlying freezes).'
    }
    if ($data.Security -and $data.Security.FailedLogons -gt 1000 -and $data.Rdp -and (@($data.Rdp.DisconnectReasons | Where-Object { $networkDropCodes -contains $_.Code }).Count -gt 0)) {
        $causes += 'RDP disconnects occur while the internet-exposed RDP listener is under brute-force load; close 3389 to the internet and check client network stability.'
    }
    if ($hangs.Count -gt 0 -and -not $azh -and @($data.Shutdowns.Dumps).Count -eq 0) {
        $causes += 'Unclean reboots with no bugcheck and no platform events: suspect hard hang (driver/firmware), power loss, or forced reset. Check pre-crash warnings and enable full dumps.'
    }
    $data.ProbableRootCauses = $causes
}

function Write-Report {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $sorted = $findings | Sort-Object @{ e = { $sevOrder[$_.Severity] } }, Area
    $sb = New-Object System.Text.StringBuilder
    $s = $data.System
    [void]$sb.AppendLine("# VM diagnostics - $($s.Computer) - $(Get-Date -Format 'yyyy-MM-dd HH:mm') ($((Get-TimeZone).Id))")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Window: last $Days days | Elevated: $isAdmin | $($s.OS) | $($s.Model) | RAM $($s.FreeRamGB)/$($s.RamGB) GB free | Last boot $($s.LastBoot) (uptime $($s.UptimeHours) h)")
    if ($data.Azure -is [System.Collections.IDictionary]) { [void]$sb.AppendLine("Azure: $($data.Azure.Name) $($data.Azure.Size) $($data.Azure.Location) zone $($data.Azure.Zone) rg $($data.Azure.ResourceGroup)") }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('## Probable root causes')
    if ($data.ProbableRootCauses.Count) { foreach ($c in $data.ProbableRootCauses) { [void]$sb.AppendLine("- $c") } } else { [void]$sb.AppendLine('- No cross-signal correlation found; see findings.') }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('## Findings')
    [void]$sb.AppendLine('| # | Severity | Area | Finding |'); [void]$sb.AppendLine('|---|---|---|---|')
    $i = 0; foreach ($f in $sorted) { $i++; [void]$sb.AppendLine("| $i | $($f.Severity) | $($f.Area) | $($f.Title -replace '\|', '/') |") }
    [void]$sb.AppendLine()
    $i = 0
    foreach ($f in $sorted) {
        $i++
        [void]$sb.AppendLine("### $i. [$($f.Severity)] $($f.Title)")
        foreach ($e in $f.Evidence) { if ($e) { [void]$sb.AppendLine("- $e") } }
        [void]$sb.AppendLine("- **Fix:** $($f.Recommendation)")
        [void]$sb.AppendLine()
    }
    [void]$sb.AppendLine('## Timeline (newest first)')
    foreach ($t in ($timeline | Sort-Object Time -Descending | Select-Object -First 120)) { [void]$sb.AppendLine(('- {0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f $t.Time, $t.Source, $t.Event)) }
    [void]$sb.AppendLine()
    if ($data.Shutdowns -and $data.Shutdowns.Unclean) {
        [void]$sb.AppendLine('## Warnings before each unclean reboot')
        foreach ($u in $data.Shutdowns.Unclean) {
            [void]$sb.AppendLine("### Reboot $($u.RebootDetected) (last sign of life $($u.LastSignOfLife), bugcheck $($u.Bugcheck))")
            if ($u.WarningsBefore.Count) { foreach ($w in $u.WarningsBefore) { [void]$sb.AppendLine("- $w") } } else { [void]$sb.AppendLine('- none (silent freeze)') }
        }
        [void]$sb.AppendLine()
    }
    [void]$sb.AppendLine('## Top recurring System errors (context / noise)')
    foreach ($e in $data.TopSystemErrors) { [void]$sb.AppendLine("- $e") }

    $reportPath = Join-Path $OutDir 'report.md'
    [IO.File]::WriteAllText($reportPath, $sb.ToString())
    $data.Findings = @($sorted)
    $data.Timeline = @($timeline | Sort-Object Time -Descending)
    $data | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $OutDir 'data.json') -Encoding UTF8

    Write-Host ''
    Write-Host "Report: $reportPath" -ForegroundColor Green
    Write-Host "Data:   $(Join-Path $OutDir 'data.json')" -ForegroundColor Green
    foreach ($c in $data.ProbableRootCauses) { Write-Host "ROOT CAUSE: $c" -ForegroundColor Yellow }
    $sorted | Select-Object Severity, Area, Title | Format-Table -AutoSize -Wrap | Out-String -Width 220 | Write-Host
}
#endregion

$steps = @(
    { Test-SystemHealth }, { Test-ShutdownsAndCrashes }, { Test-ResourceExhaustion },
    { Test-RdpAndSecurity }, { Test-DockerAndWsl }, { Test-Azure }
)
foreach ($step in $steps) {
    try { & $step } catch { Add-Finding 'Info' 'Collector' "Check failed: $step" @($_.Exception.Message) 'Investigate manually.' }
}
Add-Correlations
Write-Report
