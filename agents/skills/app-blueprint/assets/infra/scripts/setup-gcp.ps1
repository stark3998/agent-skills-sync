<#
.SYNOPSIS
    Configures the Google Cloud project for RoadTrip Copilot and writes the resulting values into .env.

.DESCRIPTION
    Idempotent; safe to re-run (e.g. after billing is enabled):
      1. Enables Maps JavaScript, Places (New), Places UI Kit, Routes, Maps SDK for iOS and the API Keys API.
      2. Creates or updates three restricted API keys:
           roadtrip-browser  HTTP-referrer restricted (app URLs + localhost): Maps JavaScript, Places (New), Places UI Kit
           roadtrip-server   API restricted to Places (New) + Routes (Container Apps egress IPs aren't static)
           roadtrip-ios      iOS bundle-id restricted (the app and its free-team test build <id>.dev,
                             ios/scripts/device-run.sh --personal-team): Maps SDK for iOS, Places (New), Places UI Kit
      3. Caps every per-day quota of the paid APIs (stays inside the free tier) and, when billing is enabled,
         creates a monthly budget alert (50/90/100% of actual spend + 100% of forecast). A budget only alerts; the
         quota caps (and the app's own soft caps) are what actually stop spend.
      4. Upserts GOOGLE_* values into the repo-root .env (and GOOGLE_MAPS_IOS_KEY into ios/Config/Secrets.xcconfig).
    OAuth clients for Google sign-in cannot be created from the CLI; the script prints the exact console values.
    Push the results to Key Vault afterwards with:  .\infra\scripts\set-secrets.ps1 -Restart

    App URLs are never hardcoded: by default they are read from Azure (az login) - every custom domain bound to the
    Container App -AppName plus its default FQDN. Pass -AppUrl to override.

.EXAMPLE
    .\infra\scripts\setup-gcp.ps1
    .\infra\scripts\setup-gcp.ps1 -ProjectId roadtrip-515520 -BudgetUsd 10
    .\infra\scripts\setup-gcp.ps1 -AppUrl https://trips.example.com
#>
[CmdletBinding()]
param(
    [string]$ProjectId = 'roadtrip-515520',
    [string[]]$AppUrl,
    [string]$AppName = 'rtc-web',
    [string]$IosBundleId = 'com.jatmadan.roadtrip',
    [string]$EnvFile,
    [int]$MapsJsDailyCap = 300,
    [int]$PlacesDailyCap = 150,
    [int]$RoutesDailyCap = 300,
    [int]$PlacesUiKitDailyCap = 250,
    [int]$BudgetUsd = 5,
    [switch]$SkipQuotas
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $EnvFile) { $EnvFile = Join-Path $repoRoot '.env' }
$utf8 = New-Object System.Text.UTF8Encoding $false

$script:Gcloud = (Get-Command gcloud -ErrorAction SilentlyContinue).Source
if (-not $script:Gcloud) {
    $candidate = Join-Path ${env:ProgramFiles(x86)} 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
    if (Test-Path $candidate) { $script:Gcloud = $candidate } else { throw 'gcloud not found; install the Google Cloud CLI.' }
}

function Invoke-Gcloud {
    # gcloud writes progress to stderr; keep it out of the error stream and fail only on a non-zero exit.
    $ErrorActionPreference = 'Continue'
    $errFile = [IO.Path]::GetTempFileName()
    try {
        $out = & $script:Gcloud @args 2> $errFile
        if ($LASTEXITCODE -ne 0) {
            throw "gcloud $($args -join ' ') failed:`n$((Get-Content $errFile -Raw))"
        }
        return $out
    } finally { Remove-Item $errFile -ErrorAction SilentlyContinue }
}

function Set-DotEnvValue([string]$Path, [string]$Key, [string]$Value) {
    $lines = if (Test-Path $Path) { [IO.File]::ReadAllLines($Path) } else { @() }
    $found = $false
    $updated = foreach ($line in $lines) {
        if ($line -match "^\s*$([regex]::Escape($Key))\s*=") { $found = $true; "$Key=$Value" } else { $line }
    }
    if (-not $found) { $updated = @($updated) + "$Key=$Value" }
    [IO.File]::WriteAllLines($Path, [string[]]$updated, $utf8)
}

function Set-XcconfigValue([string]$Path, [string]$Key, [string]$Value) {
    $lines = [IO.File]::ReadAllLines($Path)
    $found = $false
    $updated = foreach ($line in $lines) {
        if ($line -match "^\s*$([regex]::Escape($Key))\s*=") { $found = $true; "$Key = $Value" } else { $line }
    }
    if (-not $found) { $updated = @($updated) + "$Key = $Value" }
    [IO.File]::WriteAllLines($Path, [string[]]$updated, $utf8)
}

function Get-OrCreateKey([string]$DisplayName, [string[]]$RestrictionArgs) {
    $name = Invoke-Gcloud services api-keys list --project $ProjectId --filter "displayName=$DisplayName" --format 'value(name)' |
        Select-Object -First 1
    if ($name) {
        Write-Host "  update $DisplayName" -ForegroundColor Yellow
        Invoke-Gcloud services api-keys update $name --project $ProjectId @RestrictionArgs | Out-Null
    } else {
        Write-Host "  create $DisplayName" -ForegroundColor Green
        Invoke-Gcloud services api-keys create --project $ProjectId --display-name $DisplayName @RestrictionArgs | Out-Null
        $name = Invoke-Gcloud services api-keys list --project $ProjectId --filter "displayName=$DisplayName" --format 'value(name)' |
            Select-Object -First 1
    }
    return (Invoke-Gcloud services api-keys get-key-string $name --format 'value(keyString)').Trim()
}

function Set-DailyQuotaCaps([string]$Service, [int]$Cap, [string]$ProjectNumber, [hashtable]$Headers) {
    $base = "https://serviceusage.googleapis.com/v1beta1/projects/$ProjectNumber/services/$Service"
    $metrics = (Invoke-RestMethod -Headers $Headers -Uri "$base/consumerQuotaMetrics?view=FULL").metrics
    foreach ($metric in $metrics) {
        foreach ($limit in $metric.consumerQuotaLimits) {
            if ($limit.unit -notmatch '/d/') { continue }
            $bucket = $limit.quotaBuckets | Where-Object { -not $_.dimensions } | Select-Object -First 1
            if ($bucket -and $bucket.consumerOverride -and [int64]$bucket.consumerOverride.overrideValue -eq $Cap) {
                continue
            }
            # An override can't exceed the current maximum (e.g. 100/day while billing is off): already tight enough.
            # -1 means unlimited, which always needs a cap.
            if ($bucket -and -not $bucket.consumerOverride -and [int64]$bucket.defaultLimit -ge 0 -and
                [int64]$bucket.defaultLimit -le $Cap) {
                Write-Host ("  ok     {0}: {1} already {2}/day" -f $Service, $metric.displayName, $bucket.defaultLimit)
                continue
            }
            $body = @{ overrideValue = "$Cap" } | ConvertTo-Json
            try {
                if ($bucket -and $bucket.consumerOverride) {
                    $uri = "https://serviceusage.googleapis.com/v1beta1/$($bucket.consumerOverride.name)?force=true&updateMask=overrideValue"
                    Invoke-RestMethod -Method Patch -Headers $Headers -Uri $uri -Body $body -ContentType 'application/json' | Out-Null
                } else {
                    $uri = "https://serviceusage.googleapis.com/v1beta1/$($limit.name)/consumerOverrides?force=true"
                    Invoke-RestMethod -Method Post -Headers $Headers -Uri $uri -Body $body -ContentType 'application/json' | Out-Null
                }
                Write-Host ("  cap    {0}: {1} -> {2}/day" -f $Service, $metric.displayName, $Cap) -ForegroundColor Green
            } catch {
                $detail = $_.ErrorDetails.Message
                if (-not $detail -and $_.Exception.Response) {
                    $detail = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd()
                }
                Write-Warning ("could not cap {0}: {1} ({2}): {3}" -f $Service, $metric.displayName, $limit.unit, $detail)
            }
        }
    }
}

Write-Host "==> Project: $ProjectId" -ForegroundColor Cyan
$project = Invoke-Gcloud projects describe $ProjectId --format json | ConvertFrom-Json
# Bill Cloud Billing API quota to this project (gcloud's shared default client project is often rate limited).
Invoke-Gcloud services enable cloudbilling.googleapis.com --project $ProjectId | Out-Null
$billing = Invoke-Gcloud billing projects describe $ProjectId --billing-project $ProjectId --format json | ConvertFrom-Json

Write-Host '==> Enabling APIs' -ForegroundColor Cyan
$services = @(
    'apikeys.googleapis.com', 'maps-backend.googleapis.com', 'places.googleapis.com', 'placewidgets.googleapis.com',
    'routes.googleapis.com', 'maps-ios-backend.googleapis.com'
)
Invoke-Gcloud services enable @services --project $ProjectId | Out-Null
Write-Host "  enabled $($services -join ', ')"

if (-not $AppUrl) {
    # Public URLs of the deployed web app: its custom domains, then the default Container Apps FQDN.
    if (Get-Command az -ErrorAction SilentlyContinue) {
        $appId = & az resource list --resource-type Microsoft.App/containerApps --name $AppName --query '[0].id' -o tsv 2>$null
        if ($appId) {
            $hosts = & az resource show --ids $appId -o tsv 2>$null `
                --query '[properties.configuration.ingress.customDomains[].name, [properties.configuration.ingress.fqdn]][]'
            $AppUrl = @($hosts | Where-Object { $_ -and $_.Trim() } | ForEach-Object { "https://$($_.Trim())" })
        }
    }
    if (-not $AppUrl) { throw "Container App '$AppName' not found (az login?). Pass -AppUrl https://<app host>." }
}
$AppUrl = @($AppUrl | ForEach-Object { $_.TrimEnd('/') })
Write-Host "  app URLs: $($AppUrl -join ', ')"

Write-Host '==> API keys' -ForegroundColor Cyan
$referrers = (@($AppUrl | ForEach-Object { "$_/*" }) +
    @('http://localhost:5173/*', 'http://127.0.0.1:5173/*', 'http://localhost:8000/*')) -join ','
$browserKey = Get-OrCreateKey 'roadtrip-browser' @(
    "--allowed-referrers=$referrers", '--api-target=service=maps-backend.googleapis.com',
    '--api-target=service=places.googleapis.com', '--api-target=service=placewidgets.googleapis.com')
$serverKey = Get-OrCreateKey 'roadtrip-server' @(
    '--api-target=service=places.googleapis.com', '--api-target=service=routes.googleapis.com')
$iosKey = Get-OrCreateKey 'roadtrip-ios' @(
    "--allowed-bundle-ids=$IosBundleId,$IosBundleId.dev", '--api-target=service=maps-ios-backend.googleapis.com',
    '--api-target=service=places.googleapis.com', '--api-target=service=placewidgets.googleapis.com')

if (-not $SkipQuotas) {
    Write-Host '==> Daily quota caps (free-tier guard)' -ForegroundColor Cyan
    $token = (Invoke-Gcloud auth print-access-token).Trim()
    $headers = @{ Authorization = "Bearer $token"; 'x-goog-user-project' = $ProjectId }
    Set-DailyQuotaCaps 'maps-backend.googleapis.com' $MapsJsDailyCap $project.projectNumber $headers
    Set-DailyQuotaCaps 'places.googleapis.com' $PlacesDailyCap $project.projectNumber $headers
    Set-DailyQuotaCaps 'routes.googleapis.com' $RoutesDailyCap $project.projectNumber $headers
    Set-DailyQuotaCaps 'placewidgets.googleapis.com' $PlacesUiKitDailyCap $project.projectNumber $headers
}

if ($billing.billingEnabled) {
    Write-Host '==> Budget alert' -ForegroundColor Cyan
    Invoke-Gcloud services enable billingbudgets.googleapis.com --project $ProjectId | Out-Null
    $account = $billing.billingAccountName -replace '^billingAccounts/', ''
    $rules = @('percent=0.5', 'percent=0.9', 'percent=1.0', 'percent=1.0,basis=forecasted-spend')
    $budget = Invoke-Gcloud billing budgets list --billing-account $account --billing-project $ProjectId `
        --filter 'displayName=roadtrip-copilot' --format 'value(name)' | Select-Object -First 1
    if (-not $budget) {
        $createRules = [string[]]@($rules | ForEach-Object { "--threshold-rule=$_" })
        Invoke-Gcloud billing budgets create --billing-account $account --billing-project $ProjectId `
            --display-name roadtrip-copilot --calendar-period month --filter-projects "projects/$ProjectId" `
            "--budget-amount=$($BudgetUsd)USD" @createRules | Out-Null
        Write-Host "  created roadtrip-copilot budget ($BudgetUsd USD/month, alerts at 50/90/100% + forecast)" -ForegroundColor Green
    } else {
        # gcloud's `budgets update` is unreliable for threshold rules (INVALID_ARGUMENT / updateMask crash): PATCH the
        # Budget API directly; this replaces amount + rules atomically.
        $thresholds = '[' + ((@($rules | ForEach-Object {
                $basis = if ($_ -match 'forecasted') { 'FORECASTED_SPEND' } else { 'CURRENT_SPEND' }
                $pct = $_ -replace '^percent=([0-9.]+).*$', '$1'
                "{`"thresholdPercent`":$pct,`"spendBasis`":`"$basis`"}"
            })) -join ',') + ']'
        $body = "{`"amount`":{`"specifiedAmount`":{`"currencyCode`":`"USD`",`"units`":`"$BudgetUsd`"}},`"thresholdRules`":$thresholds}"
        $token = (Invoke-Gcloud auth print-access-token).Trim()
        Invoke-RestMethod -Method Patch -ContentType 'application/json' -Body $body `
            -Headers @{ Authorization = "Bearer $token"; 'x-goog-user-project' = $ProjectId } `
            -Uri "https://billingbudgets.googleapis.com/v1/$($budget)?updateMask=amount,thresholdRules" | Out-Null
        Write-Host "  updated roadtrip-copilot budget ($BudgetUsd USD/month, alerts at 50/90/100% + forecast)"
    }
}

Write-Host "==> Writing $EnvFile" -ForegroundColor Cyan
if (-not (Test-Path $EnvFile)) { Copy-Item (Join-Path $repoRoot '.env.example') $EnvFile }
Set-DotEnvValue $EnvFile 'GOOGLE_CLOUD_PROJECT' $ProjectId
Set-DotEnvValue $EnvFile 'GOOGLE_MAPS_BROWSER_KEY' $browserKey
Set-DotEnvValue $EnvFile 'GOOGLE_MAPS_SERVER_KEY' $serverKey
Set-DotEnvValue $EnvFile 'GOOGLE_MAPS_IOS_KEY' $iosKey

$xcconfig = Join-Path $repoRoot 'ios\Config\Secrets.xcconfig'
if (-not (Test-Path $xcconfig)) { Copy-Item (Join-Path $repoRoot 'ios\Config\Secrets.example.xcconfig') $xcconfig }
Set-XcconfigValue $xcconfig 'GOOGLE_MAPS_IOS_KEY' $iosKey
Write-Host "  updated $xcconfig (gitignored)"

Write-Host ''
if (-not $billing.billingEnabled) {
    Write-Warning ("Billing is NOT enabled on $ProjectId. Maps/Places/Routes calls will fail until you link an open " +
        "billing account (https://console.cloud.google.com/billing/linkedaccount?project=$ProjectId), then re-run this " +
        'script to create the budget alert and tighten quota caps whose defaults rise with billing.')
}
Write-Host @"
Manual step (no CLI/API exists for Google sign-in OAuth clients):
  1. https://console.cloud.google.com/auth/branding?project=$ProjectId
       App name: RoadTrip Copilot   Audience: External   Publish the app (or add testers)
  2. https://console.cloud.google.com/auth/clients/create?project=$ProjectId
       Web application
         Authorized JavaScript origins: $($AppUrl -join ' , ') , http://localhost:5173 , http://localhost:8000
         Authorized redirect URIs:      $(($AppUrl | ForEach-Object { "$_/auth/callback" }) -join ' , ') , http://localhost:8000/auth/callback , http://localhost:5173/auth/callback
         (sign-in uses the callback on the host the browser is on, so register every host users open)
       -> GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET in .env
       iOS   (bundle id $IosBundleId)
       -> GOOGLE_IOS_CLIENT_ID in .env, and GOOGLE_IOS_CLIENT_ID / GOOGLE_REVERSED_CLIENT_ID in ios/Config/Secrets.xcconfig
  3. .\infra\scripts\set-secrets.ps1 -Restart
"@
