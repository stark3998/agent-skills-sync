<#
.SYNOPSIS
    Pushes real secret values from a local .env file into the RoadTrip Copilot Key Vault.

.DESCRIPTION
    - Reads KEY=VALUE pairs from the repo-root .env (same keys as .env.example).
    - Maps UPPER_SNAKE keys to kebab-case Key Vault secret names (GOOGLE_CLIENT_ID -> google-client-id)
      and only writes names that Terraform created (see infra/keyvault.tf).
    - Sets only NON-EMPTY values; existing Key Vault values are never blanked.
    - Generates session-secret / jwt-secret / telegram-webhook-secret if they are missing in both .env
      and Key Vault (value still "unset"), and generates a VAPID key pair (via backend\.venv python +
      `cryptography`) if missing.
    - NEVER prints secret values. Values are passed to az via a temp file (not the command line),
      which is deleted immediately.
    - Optionally restarts the web app's active revision so Container Apps re-resolves the KV references.

.EXAMPLE
    .\infra\scripts\set-secrets.ps1
    .\infra\scripts\set-secrets.ps1 -EnvFile ..\.env.prod -Restart
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$EnvFile,
    [string]$VaultName,
    [string]$ResourceGroup = 'rg-roadtrip-copilot',
    [string]$AppName = 'rtc-web',
    [switch]$Restart
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$infraDir = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $infraDir
if (-not $EnvFile) { $EnvFile = Join-Path $repoRoot '.env' }

# Must stay in sync with local.kv_secret_names in infra/keyvault.tf.
$secretNames = @(
    'session-secret', 'jwt-secret', 'google-client-id', 'google-client-secret', 'google-ios-client-id',
    'google-maps-server-key', 'google-maps-browser-key', 'vapid-public-key', 'vapid-private-key',
    'telegram-bot-token', 'telegram-webhook-secret', 'apns-key-p8', 'apns-key-id', 'apns-team-id',
    'tomtom-key', 'aeroapi-key', 'nps-key', 'ticketmaster-key', 'cotrip-key', 'tripcheck-key', 'wsdot-key', 'udot-key',
    'idaho511-key', 'ga511-key', 'fl511-key', 'tdot-key', 'owner-email'
)
$generated = @('session-secret', 'jwt-secret', 'telegram-webhook-secret')

function Invoke-Az {
    $out = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..2] -join ' ') ... failed (exit $LASTEXITCODE)" }
    return $out
}

function Read-DotEnv([string]$Path) {
    $map = @{}
    if (-not (Test-Path $Path)) {
        Write-Warning "No env file at $Path - only generated secrets will be set."
        return $map
    }
    foreach ($line in Get-Content -Path $Path -Encoding UTF8) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $idx = $t.IndexOf('=')
        if ($idx -lt 1) { continue }
        $k = $t.Substring(0, $idx).Trim()
        if ($k.StartsWith('export ')) { $k = $k.Substring(7).Trim() }
        $v = $t.Substring($idx + 1).Trim()
        if ($v.Length -ge 2 -and (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'")))) {
            $v = $v.Substring(1, $v.Length - 2)
        }
        # Allow \n escapes for multi-line values such as APNS_KEY_P8.
        if ($k -eq 'APNS_KEY_P8') { $v = $v.Replace('\n', "`n") }
        $map[$k] = $v
    }
    return $map
}

function New-RandomSecret([int]$Bytes = 48) {
    $buf = New-Object byte[] $Bytes
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($buf)
    return ([Convert]::ToBase64String($buf)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-VapidKeyPair {
    # Returns @{ public = <b64url uncompressed P-256 point>; private = <b64url raw 32-byte scalar> }
    $py = Join-Path $repoRoot 'backend\.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) { $py = 'python' }
    $code = @'
import base64, json
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives import serialization
k = ec.generate_private_key(ec.SECP256R1())
b = lambda x: base64.urlsafe_b64encode(x).rstrip(b"=").decode()
pub = k.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
priv = k.private_numbers().private_value.to_bytes(32, "big")
print(json.dumps({"public": b(pub), "private": b(priv)}))
'@
    $json = $code | & $py -
    if ($LASTEXITCODE -ne 0) { throw 'VAPID key generation failed (needs `cryptography` in backend\.venv).' }
    return ($json | ConvertFrom-Json)
}

function Get-KvValue([string]$Name) {
    $v = & az keyvault secret show --vault-name $VaultName --name $Name --query value -o tsv 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return $v
}

function Set-KvValue([string]$Name, [string]$Value) {
    if (-not $PSCmdlet.ShouldProcess("$VaultName/$Name", 'set secret')) { return $false }
    $tmp = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($tmp, $Value, (New-Object Text.UTF8Encoding($false)))
        Invoke-Az keyvault secret set --vault-name $VaultName --name $Name --file $tmp --encoding utf-8 `
            --content-type 'text/plain' -o none | Out-Null
    } finally {
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
    }
    Write-Host "  set    $Name" -ForegroundColor Green
    return $true
}

# ---------------------------------------------------------------- resolve vault

if (-not $VaultName) {
    Push-Location $infraDir
    try { $VaultName = (& terraform output -raw key_vault_name) } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0 -or -not $VaultName) { throw 'Could not read key_vault_name from terraform output; pass -VaultName.' }
}
Write-Host "==> Key Vault: $VaultName" -ForegroundColor Cyan

$envMap = Read-DotEnv $EnvFile
$changed = 0

foreach ($name in $secretNames) {
    $envKey = $name.ToUpperInvariant().Replace('-', '_')
    $value = $null
    if ($envMap.ContainsKey($envKey)) { $value = $envMap[$envKey] }

    # Don't push obviously-local placeholder values for generated secrets.
    if ($generated -contains $name -and $value -in @('change-me-local', 'unset')) { $value = $null }

    if ($value) {
        if (Set-KvValue $name $value) { $changed++ }
        continue
    }

    if ($generated -contains $name) {
        $current = Get-KvValue $name
        if (-not $current -or $current -eq 'unset') {
            if (Set-KvValue $name (New-RandomSecret)) { $changed++ }
        } else {
            Write-Host "  keep   $name (already set)" -ForegroundColor DarkGray
        }
        continue
    }

    if ($name -notlike 'vapid-*') { Write-Host "  skip   $name (empty in .env)" -ForegroundColor DarkGray }
}

# VAPID: generate a pair only if neither .env nor Key Vault has one (keys must stay a matched pair).
$envHasVapid = $envMap.ContainsKey('VAPID_PUBLIC_KEY') -and $envMap['VAPID_PUBLIC_KEY'] -and
               $envMap.ContainsKey('VAPID_PRIVATE_KEY') -and $envMap['VAPID_PRIVATE_KEY']
if (-not $envHasVapid) {
    $pubNow = Get-KvValue 'vapid-public-key'
    $privNow = Get-KvValue 'vapid-private-key'
    if (-not $pubNow -or $pubNow -eq 'unset' -or -not $privNow -or $privNow -eq 'unset') {
        Write-Host '  generating VAPID key pair' -ForegroundColor Cyan
        $pair = New-VapidKeyPair
        if (Set-KvValue 'vapid-public-key' $pair.public) { $changed++ }
        if (Set-KvValue 'vapid-private-key' $pair.private) { $changed++ }
    } else {
        Write-Host '  keep   vapid-* (already set)' -ForegroundColor DarkGray
    }
}

Write-Host "==> $changed secret(s) written." -ForegroundColor Green

if ($Restart -and $changed -gt 0) {
    # Container Apps caches KV-referenced secrets; restarting the active revision picks up new values now
    # (otherwise they are refreshed periodically / on the next revision).
    $rev = Invoke-Az containerapp revision list -n $AppName -g $ResourceGroup --query "[?properties.active].name | [0]" -o tsv
    if ($rev) {
        Write-Host "==> Restarting revision $rev" -ForegroundColor Cyan
        Invoke-Az containerapp revision restart -n $AppName -g $ResourceGroup --revision $rev -o none | Out-Null
    }
}
