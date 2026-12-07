#Requires -Version 5.1
<#
.SYNOPSIS
Bootstrap apm-overlay on Windows.
.EXAMPLE
& ([scriptblock]::Create((Invoke-RestMethod https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.ps1)))
.EXAMPLE
.\install.ps1 -Version main -NoPersist
#>
[CmdletBinding()]
param(
    [string]$Version = $(if ($env:APM_OVERLAY_VERSION) { $env:APM_OVERLAY_VERSION } else { 'main' }),
    [string]$Repository = $(if ($env:APM_OVERLAY_REPO) { $env:APM_OVERLAY_REPO } else { 'imenkov/apm-overlay' }),
    [string]$InstallHome = $(if ($env:APM_OVERLAY_HOME) { $env:APM_OVERLAY_HOME } else { Join-Path $env:LOCALAPPDATA 'Programs\apm-overlay\repo' }),
    [string]$BinDir = $(if ($env:APM_OVERLAY_BIN_DIR) { $env:APM_OVERLAY_BIN_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\apm-overlay\bin' }),
    [string]$OverlaysDir = $env:APM_OVERLAYS_DIR,
    [string]$OverlaysDirs = $env:APM_OVERLAYS_DIRS,
    [string]$Python,
    [switch]$NoPersist,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This installer requires Windows. Use install.sh on macOS/Linux.' }
if ($Repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw 'Repository must be a GitHub owner/repo name.' }
$Version = $Version.TrimStart('@')
if (-not $Version -or $Version.StartsWith('-')) { throw 'Version must be a branch, tag or commit, not a Git option.' }
$InstallHome = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InstallHome)
$BinDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BinDir)
$url = "https://github.com/$Repository.git"

function Invoke-OverlayGit {
    param([string[]]$Arguments)
    & git @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Git command failed (exit $LASTEXITCODE): git $($Arguments -join ' ')" }
}

if ($DryRun) {
    Write-Host "[dry-run] Clone or update $url at $InstallHome; check out $Version"
    Write-Host "[dry-run] Run tools\local-install.ps1 with bin directory $BinDir (NoPersist=$NoPersist)"
    return
}
if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'Git is required but was not found on PATH. Install Git for Windows and retry.'
}

if (Test-Path -LiteralPath $InstallHome) {
    if (-not (Test-Path -LiteralPath (Join-Path $InstallHome '.git'))) {
        throw "InstallHome already exists and is not a Git checkout: $InstallHome"
    }
    $origin = & git -C $InstallHome remote get-url origin
    if ($LASTEXITCODE -ne 0 -or $origin.TrimEnd('/') -ne $url) {
        throw "Existing checkout origin does not match $url. Choose a different -InstallHome."
    }
    $changes = & git -C $InstallHome status --porcelain
    if ($LASTEXITCODE -ne 0 -or $changes) { throw 'Existing checkout has local changes or could not be inspected; refusing to update it.' }
    Invoke-OverlayGit @('-C', $InstallHome, 'fetch', '--tags', '--prune', 'origin')
} else {
    New-Item -ItemType Directory -Path (Split-Path -Parent $InstallHome) -Force | Out-Null
    Invoke-OverlayGit @('clone', '--', $url, $InstallHome)
}

# Prefer the fetched branch tip so repeat installs actually update a branch.
& git -C $InstallHome show-ref --verify --quiet "refs/remotes/origin/$Version"
if ($LASTEXITCODE -eq 0) {
    $ref = "refs/remotes/origin/$Version"
} else {
    $ref = $Version
}
Invoke-OverlayGit @('-C', $InstallHome, 'checkout', '--detach', $ref, '--')
$localInstaller = Join-Path $InstallHome 'tools\local-install.ps1'
if (-not (Test-Path -LiteralPath $localInstaller -PathType Leaf)) {
    throw "The selected version does not contain a Windows installer: $Version"
}
$options = @{
    RepoDir = $InstallHome
    BinDir = $BinDir
    NoPersist = $NoPersist
}
if ($Python) { $options.Python = $Python }
if ($PSBoundParameters.ContainsKey('OverlaysDir') -or $OverlaysDir) { $options.OverlaysDir = $OverlaysDir }
if ($PSBoundParameters.ContainsKey('OverlaysDirs') -or (
    $OverlaysDirs -and -not $PSBoundParameters.ContainsKey('OverlaysDir')
)) {
    $options.OverlaysDirs = $OverlaysDirs
}
# Run the checked-out installer in memory, like this bootstrap, so execution
# policies that block script files do not stop an in-memory bootstrap.
$installerText = [IO.File]::ReadAllText($localInstaller, [Text.Encoding]::UTF8)
& ([scriptblock]::Create($installerText)) @options
