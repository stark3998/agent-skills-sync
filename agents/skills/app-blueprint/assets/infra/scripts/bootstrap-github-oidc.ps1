<#
.SYNOPSIS
    One-time (idempotent) setup of GitHub Actions -> Azure OIDC for RoadTrip Copilot.

.DESCRIPTION
    Creates / reconciles, without any client secret:
      1. Entra app registration `gh-roadtrip-copilot` + its service principal.
      2. Federated credentials for the GitHub repo: push to main, pull_request, environment:production.
         The subject prefix is read from the repo's OIDC settings, so repos created after 2026-07-15 get the
         immutable format `repo:<owner>@<ownerId>/<repo>@<repoId>` automatically.
      3. Azure RBAC for the service principal (least privilege that still lets Terraform run end to end):
           Contributor                              rg-roadtrip-copilot
           Role Based Access Control Administrator  rg-roadtrip-copilot   CONDITION: only the roles infra/identity.tf assigns
           Role Based Access Control Administrator  Foundry account dapa  CONDITION: only the 2 Foundry roles
           Storage Blob Data Contributor            tfstate storage account (remote state + blob-lease locking)
           AcrPush                                  ACR (docker push from the runner)
           Key Vault Secrets Officer                Key Vault (Terraform refreshes/creates secret entries; deploy reads
                                                    the Telegram token)
           Reader                                   subscription (provider registration checks, data sources and
                                                    reading the Foundry role assignments in rg dapa-ai)
      4. GitHub repo variables (IDs are not secrets): AZURE_CLIENT_ID, AZURE_TENANT_ID, AZURE_SUBSCRIPTION_ID,
         ACR_NAME, RESOURCE_GROUP, DEVELOPER_OBJECT_ID.
      5. GitHub environment `production` (deployments from `main` only; required reviewer when the plan allows it).

    Re-running is safe: everything is looked up first and only missing/different items are created or updated.
    Prerequisites: `az login` as someone who can create app registrations and assign roles (Owner / UAA) on the
    scopes above; `gh auth login` with `repo` scope. -SkipGitHub skips the GitHub writes (variables/environment);
    gh is still used read-only to look up the repo's OIDC subject format unless -SubjectPrefix is given.

.EXAMPLE
    .\infra\scripts\bootstrap-github-oidc.ps1
    .\infra\scripts\bootstrap-github-oidc.ps1 -WhatIf
    .\infra\scripts\bootstrap-github-oidc.ps1 -SkipGitHub
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$GitHubRepo = 'stark3998/roadtrip-copilot',
    [string]$AppDisplayName = 'gh-roadtrip-copilot',
    [string]$SubscriptionId = 'c49edb83-3b90-4a88-9fed-6b622851c4a6',
    [string]$TenantId = 'c8a8cdf0-9270-446b-9930-3d017bf24220',
    [string]$ResourceGroup = 'rg-roadtrip-copilot',
    [string]$FoundryAccountId = '/subscriptions/c49edb83-3b90-4a88-9fed-6b622851c4a6/resourceGroups/dapa-ai/providers/Microsoft.CognitiveServices/accounts/dapa',
    # Owner's Entra object id: CI passes it as TF_VAR_developer_object_id so local-dev data-plane roles stay with the owner.
    [string]$DeveloperObjectId = '9e25480a-7954-4e4b-95bb-cc57535932eb',
    [string]$GitHubEnvironment = 'production',
    [string[]]$EnvironmentReviewers = @('stark3998'),
    # Override the OIDC subject prefix (default: read from the repo's OIDC customization via gh).
    [string]$SubjectPrefix,
    [switch]$SkipGitHub
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$infraDir = Split-Path -Parent $PSScriptRoot
$armApi = '2022-04-01'
$issuer = 'https://token.actions.githubusercontent.com'

# Built-in role definition GUIDs (stable across tenants).
$roles = @{
    Contributor                  = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
    Reader                       = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
    RbacAdmin                    = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168' # Role Based Access Control Administrator
    AcrPush                      = '8311e382-0749-4cb8-b61a-304f252e45ec'
    AcrPull                      = '7f951dda-4ed3-4680-a7ca-43fe172d538d'
    KvSecretsUser                = '4633458b-17de-408a-b874-0445c86b69e6'
    KvSecretsOfficer             = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
    StorageQueueDataContributor  = '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
    StorageBlobDataContributor   = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
    WebPubSubServiceOwner        = '12cf5a90-567b-43ae-8102-96cf46c7d9b4'
    CommunicationEmailOwner      = '09976791-48a7-449e-bb21-39d1a415f350' # Communication and Email Service Owner
    FoundryUser                  = '53ca6127-db72-4b80-b1b0-d745d6d5456d' # formerly "Azure AI User"
    CognitiveServicesOpenAIUser  = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
}

# ---------------------------------------------------------------- helpers

function Invoke-Az {
    $out = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..2] -join ' ') ... failed (exit $LASTEXITCODE)" }
    return $out
}

function Invoke-AzJson {
    $raw = Invoke-Az @args -o json
    if (-not $raw) { return $null }
    return (($raw | Out-String) | ConvertFrom-Json)
}

# Runs a native command whose failure is handled by the caller via $LASTEXITCODE. Windows PowerShell 5.1 turns
# redirected stderr into terminating errors under ErrorActionPreference=Stop, so relax it for this call only.
function Invoke-Quiet {
    $exe, $rest = $args
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & $exe @rest 2>$null } finally { $ErrorActionPreference = $prev }
    return $out
}

function Invoke-Gh {
    $out = & gh @args
    if ($LASTEXITCODE -ne 0) { throw "gh $($args[0..2] -join ' ') ... failed (exit $LASTEXITCODE)" }
    return $out
}

function Write-TempJson($Object) {
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, ($Object | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
    return $tmp
}

# ABAC delegation condition: the principal may only create/delete assignments of the listed roles.
function New-RoleConstraintCondition([string[]]$RoleGuids) {
    $set = ($RoleGuids | Sort-Object -Unique) -join ', '
    return @"
(
 (
  !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
 )
 OR
 (
  @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$set}
 )
)
AND
(
 (
  !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
 )
 OR
 (
  @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$set}
 )
)
"@
}

function Format-Condition([string]$c) { if (-not $c) { return '' } return (($c -replace '\s+', ' ').Trim()) }

function Set-RoleAssignment {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$PrincipalId,
        [Parameter(Mandatory)][string]$RoleGuid,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Scope,
        [string]$Condition
    )
    # (no '&' in the URI: az.cmd runs through cmd.exe, which would treat it as a command separator)
    $listUri = "https://management.azure.com$Scope/providers/Microsoft.Authorization/roleAssignments"
    $existing = Invoke-AzJson rest --method get --uri $listUri --uri-parameters "api-version=$armApi" "`$filter=principalId eq '$PrincipalId'"
    $match = @($existing.value | Where-Object {
            $_.properties.scope -eq $Scope -and $_.properties.roleDefinitionId -like "*/$RoleGuid"
        }) | Select-Object -First 1

    $name = [guid]::NewGuid().ToString()
    if ($match) {
        $haveCond = ''
        if ($match.properties.PSObject.Properties.Name -contains 'condition') { $haveCond = $match.properties.condition }
        if ((Format-Condition $haveCond) -eq (Format-Condition $Condition)) {
            Write-Host "  keep   $Label" -ForegroundColor DarkGray
            return
        }
        $name = $match.name   # update the condition in place
    }

    if (-not $PSCmdlet.ShouldProcess("$Label", 'assign role')) { return }

    $props = [ordered]@{
        roleDefinitionId = "/subscriptions/$SubscriptionId/providers/Microsoft.Authorization/roleDefinitions/$RoleGuid"
        principalId      = $PrincipalId
        principalType    = 'ServicePrincipal'
    }
    if ($Condition) {
        $props.condition = $Condition
        $props.conditionVersion = '2.0'
    }
    $body = Write-TempJson @{ properties = $props }
    $putUri = "https://management.azure.com$Scope/providers/Microsoft.Authorization/roleAssignments/$($name)?api-version=$armApi"
    try {
        # A brand-new service principal can take a little while to replicate (PrincipalNotFound).
        for ($i = 1; $i -le 5; $i++) {
            Invoke-Quiet az rest --method put --uri $putUri --body "@$body" -o none | Out-Null
            if ($LASTEXITCODE -eq 0) { break }
            Write-Host "  retry  $Label (attempt $i)" -ForegroundColor Yellow
            Start-Sleep -Seconds (10 * $i)
        }
        # Last attempt surfaces az's error message and throws on failure.
        if ($LASTEXITCODE -ne 0) { Invoke-Az rest --method put --uri $putUri --body "@$body" -o none | Out-Null }
    } finally {
        Remove-Item $body -Force -ErrorAction SilentlyContinue
    }
    $verb = if ($match) { 'update' } else { 'add' }
    Write-Host "  $verb    $Label" -ForegroundColor Green
}

# ---------------------------------------------------------------- Azure context

Write-Host '==> Azure context' -ForegroundColor Cyan
Invoke-Az account set --subscription $SubscriptionId | Out-Null
$acct = Invoke-AzJson account show
if ($acct.tenantId -ne $TenantId) { throw "Logged-in tenant $($acct.tenantId) != expected $TenantId" }

# Resource names come from the live deployment (random suffix), so nothing is hard-coded here.
$acr = Invoke-AzJson acr list -g $ResourceGroup --query '[0].{id:id,name:name}'
$kv = Invoke-AzJson keyvault list -g $ResourceGroup --query '[0].{id:id,name:name}'
if (-not $acr -or -not $kv) { throw "ACR / Key Vault not found in $ResourceGroup - apply infra first." }

$backend = @{}
foreach ($line in Get-Content (Join-Path $infraDir 'backend.hcl')) {
    if ($line -match '^\s*(\w+)\s*=\s*"?([^"]*)"?\s*$') { $backend[$Matches[1]] = $Matches[2] }
}
$stateSa = Invoke-AzJson storage account show -g $backend.resource_group_name -n $backend.storage_account_name --query '{id:id}'
$rgId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"
Write-Host "  ACR $($acr.name) | KV $($kv.name) | state $($backend.storage_account_name)"

# ---------------------------------------------------------------- app registration + SP

Write-Host "==> App registration '$AppDisplayName'" -ForegroundColor Cyan
$appId = Invoke-Az ad app list --display-name $AppDisplayName --query '[0].appId' -o tsv
if (-not $appId) {
    if ($PSCmdlet.ShouldProcess($AppDisplayName, 'create app registration')) {
        $appId = Invoke-Az ad app create --display-name $AppDisplayName --sign-in-audience AzureADMyOrg --query appId -o tsv
        Write-Host "  add    app $appId" -ForegroundColor Green
    }
} else {
    Write-Host "  keep   app $appId" -ForegroundColor DarkGray
}
if (-not $appId) { Write-Warning 'WhatIf: stopping before SP/credential/role steps.'; return }

$spId = Invoke-Quiet az ad sp show --id $appId --query id -o tsv
if ($LASTEXITCODE -ne 0 -or -not $spId) {
    $spId = Invoke-Az ad sp create --id $appId --query id -o tsv
    Write-Host "  add    service principal $spId" -ForegroundColor Green
} else {
    Write-Host "  keep   service principal $spId" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------- federated credentials

if (-not $SubjectPrefix) {
    # Read-only lookup, done even with -SkipGitHub: guessing the legacy format for a repo that uses immutable
    # subjects would silently break every federated credential.
    $oidcRaw = Invoke-Quiet gh api "repos/$GitHubRepo/actions/oidc/customization/sub"
    if ($LASTEXITCODE -ne 0 -or -not $oidcRaw) {
        throw "Could not read the OIDC subject format of $GitHubRepo via gh; pass -SubjectPrefix explicitly."
    }
    $oidc = ($oidcRaw | Out-String) | ConvertFrom-Json
    if ($oidc.PSObject.Properties.Name -contains 'use_default' -and -not $oidc.use_default) {
        Write-Warning 'Repo uses a CUSTOM OIDC subject template; verify the subjects below match it (or pass -SubjectPrefix).'
    }
    $SubjectPrefix = "repo:$GitHubRepo"
    if ($oidc.PSObject.Properties.Name -contains 'sub_claim_prefix' -and $oidc.sub_claim_prefix) {
        $SubjectPrefix = $oidc.sub_claim_prefix   # immutable format: repo:<owner>@<id>/<repo>@<id>
    }
}
Write-Host "==> Federated credentials (subject prefix '$SubjectPrefix')" -ForegroundColor Cyan

$wanted = [ordered]@{
    'github-main'                       = "${SubjectPrefix}:ref:refs/heads/main"
    'github-pull-request'               = "${SubjectPrefix}:pull_request"
    "github-env-$GitHubEnvironment"     = "${SubjectPrefix}:environment:$GitHubEnvironment"
}
$have = @(Invoke-AzJson ad app federated-credential list --id $appId)
foreach ($k in $wanted.Keys) {
    $cur = $have | Where-Object { $_.name -eq $k } | Select-Object -First 1
    if ($cur -and $cur.subject -eq $wanted[$k] -and $cur.issuer -eq $issuer) {
        Write-Host "  keep   $k" -ForegroundColor DarkGray
        continue
    }
    if (-not $PSCmdlet.ShouldProcess($k, 'set federated credential')) { continue }
    $file = Write-TempJson ([ordered]@{
            name        = $k
            issuer      = $issuer
            subject     = $wanted[$k]
            description = "GitHub Actions OIDC for $GitHubRepo"
            audiences   = @('api://AzureADTokenExchange')
        })
    try {
        if ($cur) {
            Invoke-Az ad app federated-credential update --id $appId --federated-credential-id $k --parameters "@$file" -o none | Out-Null
            Write-Host "  update $k -> $($wanted[$k])" -ForegroundColor Green
        } else {
            Invoke-Az ad app federated-credential create --id $appId --parameters "@$file" -o none | Out-Null
            Write-Host "  add    $k -> $($wanted[$k])" -ForegroundColor Green
        }
    } finally { Remove-Item $file -Force -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- RBAC

Write-Host '==> Role assignments' -ForegroundColor Cyan

# Exactly the role definitions infra/identity.tf assigns inside the RG (UAMI + developer). Keep in sync.
$rgDelegable = @(
    $roles.AcrPull, $roles.KvSecretsUser, $roles.KvSecretsOfficer, $roles.StorageQueueDataContributor,
    $roles.StorageBlobDataContributor, $roles.WebPubSubServiceOwner, $roles.CommunicationEmailOwner
)
$foundryDelegable = @($roles.FoundryUser, $roles.CognitiveServicesOpenAIUser)

Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.Contributor -Label "Contributor @ $ResourceGroup" -Scope $rgId
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.RbacAdmin -Label "RBAC Administrator (conditional) @ $ResourceGroup" `
    -Scope $rgId -Condition (New-RoleConstraintCondition $rgDelegable)
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.RbacAdmin -Label 'RBAC Administrator (conditional) @ Foundry dapa' `
    -Scope $FoundryAccountId -Condition (New-RoleConstraintCondition $foundryDelegable)
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.StorageBlobDataContributor `
    -Label "Storage Blob Data Contributor @ $($backend.storage_account_name)" -Scope $stateSa.id
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.AcrPush -Label "AcrPush @ $($acr.name)" -Scope $acr.id
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.KvSecretsOfficer -Label "Key Vault Secrets Officer @ $($kv.name)" -Scope $kv.id
Set-RoleAssignment -PrincipalId $spId -RoleGuid $roles.Reader -Label 'Reader @ subscription' -Scope "/subscriptions/$SubscriptionId"

# ---------------------------------------------------------------- GitHub

if ($SkipGitHub) {
    Write-Host '==> Skipping GitHub (variables/environment).' -ForegroundColor Yellow
} else {
    Write-Host "==> GitHub variables on $GitHubRepo" -ForegroundColor Cyan
    $vars = [ordered]@{
        AZURE_CLIENT_ID       = $appId
        AZURE_TENANT_ID       = $TenantId
        AZURE_SUBSCRIPTION_ID = $SubscriptionId
        ACR_NAME              = $acr.name
        RESOURCE_GROUP        = $ResourceGroup
        DEVELOPER_OBJECT_ID   = $DeveloperObjectId
    }
    foreach ($k in $vars.Keys) {
        if ($PSCmdlet.ShouldProcess($k, 'gh variable set')) {
            Invoke-Gh variable set $k --body $vars[$k] --repo $GitHubRepo | Out-Null
            Write-Host "  set    $k = $($vars[$k])" -ForegroundColor Green
        }
    }

    Write-Host "==> GitHub environment '$GitHubEnvironment'" -ForegroundColor Cyan
    if ($PSCmdlet.ShouldProcess($GitHubEnvironment, 'create/update environment')) {
        $reviewers = @(foreach ($r in $EnvironmentReviewers) {
                @{ type = 'User'; id = [int64](Invoke-Gh api "users/$r" --jq .id) }
            })
        $branchPolicy = @{ protected_branches = $false; custom_branch_policies = $true }
        # Protection rules on PRIVATE repos need GitHub Pro/Team/Enterprise. Try the strongest setup first and
        # degrade: reviewers + main-only -> main-only -> plain environment. The deploy workflow additionally
        # refuses to run from any ref other than refs/heads/main, and the OIDC subject is bound to this env.
        $attempts = @(
            @{ label = "required reviewer(s) $($EnvironmentReviewers -join ', ') + main-only"; branches = $true
               body = [ordered]@{ prevent_self_review = $false; reviewers = $reviewers; deployment_branch_policy = $branchPolicy } },
            @{ label = 'main-only deployments (no required reviewers)'; branches = $true
               body = [ordered]@{ deployment_branch_policy = $branchPolicy } },
            @{ label = 'no protection rules (plan does not support them)'; branches = $false
               body = [ordered]@{} }
        )
        $applied = $null
        foreach ($a in $attempts) {
            $file = Write-TempJson $a.body
            try {
                Invoke-Quiet gh api -X PUT "repos/$GitHubRepo/environments/$GitHubEnvironment" --input $file | Out-Null
            } finally { Remove-Item $file -Force -ErrorAction SilentlyContinue }
            if ($LASTEXITCODE -eq 0) { $applied = $a; break }
        }
        if (-not $applied) { throw "Could not create GitHub environment '$GitHubEnvironment'." }
        if ($applied -ne $attempts[0]) { Write-Warning "Environment protection limited by the GitHub plan: $($applied.label)." }
        Write-Host "  set    environment: $($applied.label)" -ForegroundColor Green

        if ($applied.branches) {
            $policies = (Invoke-Gh api "repos/$GitHubRepo/environments/$GitHubEnvironment/deployment-branch-policies") |
                Out-String | ConvertFrom-Json
            if (-not ($policies.branch_policies | Where-Object { $_.name -eq 'main' })) {
                Invoke-Gh api -X POST "repos/$GitHubRepo/environments/$GitHubEnvironment/deployment-branch-policies" `
                    -f name=main -f type=branch | Out-Null
                Write-Host '  add    deployment branch policy: main' -ForegroundColor Green
            } else {
                Write-Host '  keep   deployment branch policy: main' -ForegroundColor DarkGray
            }
        }
    }
}

Write-Host ''
Write-Host '==> Done' -ForegroundColor Green
Write-Host "  AZURE_CLIENT_ID (app id) : $appId"
Write-Host "  Service principal obj id : $spId"
Write-Host "  Subjects                 : $($wanted.Values -join ' | ')"
