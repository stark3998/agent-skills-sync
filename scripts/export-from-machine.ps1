[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Prune
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot

$mappings = @(
    @{ Source = Join-Path $HOME '.claude\agents'; Destination = Join-Path $repoRoot 'claude\agents' },
    @{ Source = Join-Path $HOME '.claude\skills'; Destination = Join-Path $repoRoot 'claude\skills' },
    @{ Source = Join-Path $HOME '.agents\skills'; Destination = Join-Path $repoRoot 'agents\skills' },
    @{ Source = Join-Path $HOME '.agents\hooks'; Destination = Join-Path $repoRoot 'agents\hooks' },
    @{ Source = Join-Path $HOME '.copilot\agents'; Destination = Join-Path $repoRoot 'copilot\agents' },
    @{ Source = Join-Path $HOME '.copilot\instructions'; Destination = Join-Path $repoRoot 'copilot\instructions' },
    @{ Source = Join-Path $HOME '.copilot\skills'; Destination = Join-Path $repoRoot 'copilot\skills' },
    @{ Source = Join-Path $HOME '.copilot\hooks'; Destination = Join-Path $repoRoot 'copilot\hooks' },
    @{ Source = Join-Path $HOME '.github\hooks'; Destination = Join-Path $repoRoot 'github\hooks' },
    @{ Source = Join-Path $env:APPDATA 'Code\User\prompts'; Destination = Join-Path $repoRoot 'vscode-user\prompts' }
)

$fileMappings = @(
    @{ Source = Join-Path $HOME '.copilot\copilot-instructions.md'; Destination = Join-Path $repoRoot 'copilot\copilot-instructions.md' },
    @{ Source = Join-Path $HOME '.copilot\mcp-config.json'; Destination = Join-Path $repoRoot 'copilot\mcp-config.json' },
    @{ Source = Join-Path $env:APPDATA 'Code\User\mcp.json'; Destination = Join-Path $repoRoot 'vscode-user\mcp.json' }
)

$excludeDirectoryNames = @(
    '.git',
    'backups',
    'downloads',
    'file-history',
    'ide',
    'plans',
    'projects',
    'session-env',
    'sessions',
    'shell-snapshots',
    'telemetry'
)

$excludeFilePatterns = @(
    '.credentials.json',
    'credentials.json',
    '*.token',
    '*.secret',
    '*.key',
    '.env',
    '.env.*',
    '*.pem',
    '*.pfx',
    '*.p12',
    '*.log',
    '*.tmp'
)

function Copy-MappedTree {
    param(
        [Parameter(Mandatory)] [string]$Source,
        [Parameter(Mandatory)] [string]$Destination
    )

    if (-not (Test-Path -LiteralPath $Source)) {
        Write-Warning "Skipping missing source: $Source"
        return
    }

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination | Out-Null
    }

    $robocopyArgs = @(
        $Source,
        $Destination,
        '/E',
        '/R:2',
        '/W:1',
        '/NFL',
        '/NDL',
        '/NP'
    )

    if ($Prune) {
        $robocopyArgs += '/MIR'
    }

    if ($excludeDirectoryNames.Count -gt 0) {
        $robocopyArgs += '/XD'
        $robocopyArgs += $excludeDirectoryNames
    }

    if ($excludeFilePatterns.Count -gt 0) {
        $robocopyArgs += '/XF'
        $robocopyArgs += $excludeFilePatterns
    }

    if ($PSCmdlet.ShouldProcess($Destination, "Copy from $Source")) {
        & robocopy @robocopyArgs | Out-Host
        $exitCode = $LASTEXITCODE
        if ($exitCode -gt 7) {
            throw "robocopy failed with exit code $exitCode while copying $Source"
        }
    }
}

function Copy-MappedFile {
    param(
        [Parameter(Mandatory)] [string]$Source,
        [Parameter(Mandatory)] [string]$Destination
    )

    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        Write-Warning "Skipping missing source: $Source"
        return
    }

    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent | Out-Null
    }

    if ($PSCmdlet.ShouldProcess($Destination, "Copy from $Source")) {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force
    }
}

foreach ($mapping in $mappings) {
    Copy-MappedTree -Source $mapping.Source -Destination $mapping.Destination
}

foreach ($mapping in $fileMappings) {
    Copy-MappedFile -Source $mapping.Source -Destination $mapping.Destination
}

# This repo is public: scrub internal endpoints and work identifiers from the exported copies.
$redactions = @(
    @{ Pattern = 'https://[a-z0-9-]+\.[a-z0-9-]+\.[a-z0-9]+\.azurecontainerapps\.io/mcp'; Replacement = 'https://<your-identity-hub-mcp-host>/mcp' },
    @{ Pattern = '[A-Za-z0-9._%+-]+@deloitte\.com'; Replacement = 'you@example.com' }
)

$redactRoots = @($mappings.Destination) + @($fileMappings.Destination) | Where-Object { Test-Path -LiteralPath $_ }
$redactFiles = Get-ChildItem -LiteralPath $redactRoots -Recurse -File -Include '*.md', '*.json', '*.tf', '*.ps1', '*.sh', '*.yaml', '*.yml', '*.ts'
foreach ($file in $redactFiles) {
    $content = [System.IO.File]::ReadAllText($file.FullName)
    $updated = $content
    foreach ($r in $redactions) {
        $updated = [regex]::Replace($updated, $r.Pattern, $r.Replacement)
    }
    if ($updated -ne $content -and $PSCmdlet.ShouldProcess($file.FullName, 'Redact')) {
        [System.IO.File]::WriteAllText($file.FullName, $updated)
        Write-Host "Redacted: $($file.FullName)"
    }
}

Write-Host 'Export complete. Review with: git status --short'
