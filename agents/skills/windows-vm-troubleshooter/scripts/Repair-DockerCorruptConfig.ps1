<#
.SYNOPSIS
  Repairs Docker Desktop start failures caused by config/state files corrupted during an unclean shutdown.

.DESCRIPTION
  1. Finds NUL-filled / unparseable Docker config files (see DockerCorruption.ps1).
  2. Stops Docker Desktop processes (by PID).
  3. Backs each corrupt file up to -BackupDir, then deletes it (Docker regenerates them on start).
  4. Runs wsl --shutdown, starts Docker Desktop and waits for the engine.
  Images, containers and volumes (docker_data.vhdx) are NOT touched. Docker Hub login may need redoing.

.EXAMPLE
  .\Repair-DockerCorruptConfig.ps1 -WhatIf
  .\Repair-DockerCorruptConfig.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [string]$BackupDir = (Join-Path $env:USERPROFILE ("docker-corrupt-backup-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))),
    [switch]$NoRestart,
    [int]$EngineTimeoutSec = 240,
    [string[]]$Roots
)
. (Join-Path $PSScriptRoot 'DockerCorruption.ps1')

$corrupt = @(if ($Roots) { Find-DockerCorruptFiles -Roots $Roots } else { Find-DockerCorruptFiles })
if ($corrupt.Count -eq 0) {
    Write-Host 'No corrupted Docker config files found. Nothing to repair.' -ForegroundColor Green
    return
}
Write-Host "Corrupted files ($($corrupt.Count)):" -ForegroundColor Yellow
$corrupt | Format-Table Path, Bytes, NullBytes, JsonValid, LastWrite -AutoSize | Out-String -Width 250 | Write-Host

if (-not $PSCmdlet.ShouldProcess("$($corrupt.Count) Docker file(s)", 'Stop Docker, back up and delete corrupted files, restart Docker')) { return }

$pattern = '^(Docker Desktop|com\.docker\..*|vpnkit|docker-sandbox)$'
for ($i = 0; $i -lt 5; $i++) {
    $procs = @(Get-Process | Where-Object { $_.ProcessName -match $pattern })
    if ($procs.Count -eq 0) { break }
    foreach ($p in $procs) { Write-Host "Stopping $($p.ProcessName) ($($p.Id))"; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
}
$left = @(Get-Process | Where-Object { $_.ProcessName -match $pattern })
if ($left.Count) { throw "Could not stop: $(($left | ForEach-Object { "$($_.ProcessName)($($_.Id))" }) -join ', ')" }

New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
foreach ($f in $corrupt) {
    $dest = Join-Path $BackupDir ((($f.Path -replace '^[A-Za-z]:\\', '') -replace '[\\/:]', '_') + '.bak')
    Copy-Item -LiteralPath $f.Path -Destination $dest -Force
    Remove-Item -LiteralPath $f.Path -Force
    Write-Host "Removed $($f.Path)  (backup: $dest)"
}

& wsl.exe --shutdown
Write-Host 'WSL shut down.'
if ($NoRestart) { return }

$exe = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
if (-not (Test-Path $exe)) { Write-Warning "Docker Desktop not found at $exe"; return }
Start-Process $exe
Write-Host "Started Docker Desktop; waiting up to $EngineTimeoutSec s for the engine..."
$deadline = (Get-Date).AddSeconds($EngineTimeoutSec)
$up = $false
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    & docker version --format '{{.Server.Version}}' 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $up = $true; break }
}
if ($up) {
    Write-Host "Docker engine is up: $(& docker version --format '{{.Server.Version}}' 2>$null)" -ForegroundColor Green
    $still = @(Find-DockerCorruptFiles)
    if ($still.Count) { Write-Warning "Still corrupt after restart: $(($still.Path) -join ', ')" }
} else {
    Write-Warning 'Engine did not come up. Check the latest "backend crashed" line in %LOCALAPPDATA%\Docker\log\host\com.docker.backend.exe.log'
}
