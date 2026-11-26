# Shared helper: detects Docker Desktop config/state files corrupted by an unclean shutdown
# (files left filled with NUL bytes, or JSON that no longer parses). Dot-source this file.

function Find-DockerCorruptFiles {
    param(
        [string[]]$Roots = @("$env:APPDATA\Docker", "$env:LOCALAPPDATA\Docker", "$env:USERPROFILE\.docker")
    )
    $textExts = '.json', '.toml', '.yaml', '.yml', '.txt', '.conf'
    $skipDirs = '\\(log|wsl|vms|cache|Cache|GPUCache|Code Cache|blob_storage|IndexedDB|Local Storage|Session Storage|extensions)\\'

    foreach ($root in $Roots) {
        if (-not (Test-Path $root)) { continue }
        Get-ChildItem $root -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Length -gt 0 -and $_.Length -le 1MB -and
                ($textExts -contains $_.Extension.ToLower() -or $_.Extension -eq '') -and
                $_.FullName -notmatch $skipDirs
            } |
            ForEach-Object {
                $bytes = [IO.File]::ReadAllBytes($_.FullName)
                $nulls = @($bytes -eq 0).Count
                $isText = $textExts -contains $_.Extension.ToLower()
                $jsonValid = $null
                if ($_.Extension -eq '.json' -and $nulls -eq 0) {
                    try { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json -ErrorAction Stop | Out-Null; $jsonValid = $true }
                    catch { $jsonValid = $false }
                }
                # Extensionless files may legitimately be binary, so only flag them when mostly NUL.
                $corrupt = ($isText -and $nulls -gt 0) -or
                           ($_.Extension -eq '' -and $nulls -gt ($bytes.Length / 2)) -or
                           ($jsonValid -eq $false)
                if ($corrupt) {
                    [pscustomobject]@{
                        Path      = $_.FullName
                        Bytes     = $bytes.Length
                        NullBytes = $nulls
                        AllNull   = ($nulls -eq $bytes.Length)
                        JsonValid = $jsonValid
                        LastWrite = $_.LastWriteTime
                    }
                }
            }
    }
}
