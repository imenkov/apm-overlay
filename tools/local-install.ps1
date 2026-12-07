#Requires -Version 5.1
<#
.SYNOPSIS
Install apm-overlay on Windows with a dedicated virtual environment.
.DESCRIPTION
Creates a CMD launcher and configures this process and, by default, the user's
environment. Other open terminals must be restarted to pick up persistent changes.
.PARAMETER NoPersist
Configure only this process, without changing the persistent user environment.
.PARAMETER DryRun
Print planned actions without changing files or environment variables.
.PARAMETER Python
Python executable to use. Defaults to a working py -3, python, or python3.
#>
[CmdletBinding()]
param(
    [string]$RepoDir,
    [string]$BinDir = $(if ($env:APM_OVERLAY_BIN_DIR) { $env:APM_OVERLAY_BIN_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\apm-overlay\bin' }),
    [string]$OverlaysDir = $env:APM_OVERLAYS_DIR,
    [string]$OverlaysDirs = $env:APM_OVERLAYS_DIRS,
    [string]$Python,
    [switch]$NoPersist,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Find-OverlayPython {
    param([string]$Executable)
    $ErrorActionPreference = 'Continue'
    $candidates = @('py', 'python', 'python3')
    if ($Executable) { $candidates = @($Executable) }
    foreach ($candidate in $candidates) {
        $command = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue
        if (-not $command) { continue }
        $arguments = @()
        if (-not $Executable -and $candidate -eq 'py') { $arguments += '-3' }
        $arguments += @('-c', 'import sys; assert sys.version_info >= (3, 9); print(sys.executable)')
        $output = @(& $command.Source @arguments 2>$null)
        if ($LASTEXITCODE -eq 0 -and $output -and (Test-Path -LiteralPath $output[-1] -PathType Leaf)) {
            return [string]$output[-1]
        }
    }
    throw 'A working Python 3.9+ is required. Install Python from python.org, then retry (or pass -Python with its executable path). Windows Store aliases alone are not a Python installation.'
}

function Invoke-OverlayPython {
    param([string]$Executable, [string[]]$Arguments)
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Python command failed (exit $LASTEXITCODE): $Executable $($Arguments -join ' ')"
    }
}

function Add-OverlayBinToPath {
    param([string]$Existing, [string]$Directory)
    foreach ($entry in ($Existing -split ';')) {
        if ($entry.Trim().TrimEnd('\', '/') -ieq $Directory.TrimEnd('\', '/')) {
            return $Existing
        }
    }
    if ([string]::IsNullOrEmpty($Existing)) { return $Directory }
    return "$Directory;$Existing"
}

function Get-OverlayLongPath {
    param([string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    if (-not $full.Contains('~')) { return $full }
    # Expand 8.3 short names (for example C:\Users\RUNNER~1) on the deepest
    # existing ancestor; the remainder may not exist yet.
    $existing = $full
    $suffix = ''
    while ($existing -and -not (Test-Path -LiteralPath $existing)) {
        $suffix = '\' + (Split-Path -Leaf $existing) + $suffix
        $existing = Split-Path -Parent $existing
    }
    if (-not $existing) { return $full }
    try {
        if (-not ('ApmOverlay.NativePath' -as [type])) {
            Add-Type -Namespace ApmOverlay -Name NativePath -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint bufferLength);
'@
        }
        $buffer = [Text.StringBuilder]::new(32768)
        if ([ApmOverlay.NativePath]::GetLongPathName($existing, $buffer, $buffer.Capacity) -gt 0) {
            return $buffer.ToString() + $suffix
        }
    } catch {
        Write-Verbose "Could not expand short path names in ${full}: $_"
    }
    return $full
}

function ConvertTo-OverlayLauncherPath {
    param([string]$Path, [string]$LocalAppData)
    # CMD decodes batch files with the console code page, so keep the launcher
    # ASCII and let CMD expand %LOCALAPPDATA% (which may be Unicode) at runtime.
    $Path = Get-OverlayLongPath $Path
    $root = if ($LocalAppData) { (Get-OverlayLongPath $LocalAppData).TrimEnd('\', '/') } else { '' }
    if ($root -and $Path.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
        $result = '%LOCALAPPDATA%' + $Path.Substring($root.Length).Replace('%', '%%')
    } else {
        $result = $Path.Replace('%', '%%')
    }
    if ($result -match '[^\x20-\x7E]') {
        throw "The launcher cannot reference non-ASCII path '$Path' outside %LOCALAPPDATA%. Install the repository under %LOCALAPPDATA% or an ASCII-only path."
    }
    return $result
}

function Get-OverlayEnvironment {
    param([string]$Name, [string]$Target)
    return [Environment]::GetEnvironmentVariable($Name, $Target)
}

function Set-OverlayEnvironment {
    param([string]$Name, [string]$Value, [string]$Target)
    [Environment]::SetEnvironmentVariable($Name, $Value, $Target)
}

function Update-OverlayEnvironment {
    param(
        [string]$Directory,
        [string]$Library,
        [string]$Libraries,
        [switch]$NoPersist,
        [switch]$DryRun
    )
    $targets = @('Process')
    if (-not $NoPersist) { $targets += 'User' }
    $usePlural = @($Libraries -split ';' | Where-Object { $_ }).Count -gt 0
    foreach ($target in $targets) {
        $path = Add-OverlayBinToPath (Get-OverlayEnvironment 'Path' $target) $Directory
        if ($DryRun) {
            Write-Host "[dry-run] Configure $target PATH with $Directory"
            Write-Host "[dry-run] Configure $target overlay libraries (clear the unselected variable)"
        } else {
            Set-OverlayEnvironment 'Path' $path $target
            if ($usePlural) {
                Set-OverlayEnvironment 'APM_OVERLAYS_DIRS' $Libraries $target
                Set-OverlayEnvironment 'APM_OVERLAYS_DIR' $null $target
            } else {
                Set-OverlayEnvironment 'APM_OVERLAYS_DIRS' $null $target
                Set-OverlayEnvironment 'APM_OVERLAYS_DIR' $Library $target
            }
        }
    }
}

if ($env:OS -ne 'Windows_NT') { throw 'This installer requires Windows. Use tools/local-install.sh on macOS/Linux.' }
if (-not $RepoDir) { $RepoDir = Split-Path -Parent $PSScriptRoot }
$RepoDir = (Resolve-Path -LiteralPath $RepoDir).ProviderPath
$BinDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BinDir)
if ($BinDir.Contains(';')) { throw 'BinDir cannot contain a semicolon because it is added to PATH.' }
$scriptPath = Join-Path $RepoDir 'tools\apm-overlay'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw "Expected CLI script not found: $scriptPath" }
if ($PSBoundParameters.ContainsKey('OverlaysDir') -and -not $PSBoundParameters.ContainsKey('OverlaysDirs')) {
    $OverlaysDirs = ''
}
if (-not $OverlaysDir) { $OverlaysDir = Join-Path $RepoDir 'overlays' }
$venvDir = Join-Path $RepoDir '.venv'
$venvPython = Join-Path $venvDir 'Scripts\python.exe'
$launcher = Join-Path $BinDir 'apm-overlay.cmd'
$launcherPython = ConvertTo-OverlayLauncherPath $venvPython $env:LOCALAPPDATA
$launcherScript = ConvertTo-OverlayLauncherPath $scriptPath $env:LOCALAPPDATA

Write-Host "Installing apm-overlay from $RepoDir"
if ($DryRun) {
    Write-Host "[dry-run] Create or reuse Windows virtual environment at $venvDir"
    Write-Host "[dry-run] Install click and pyyaml; write launcher $launcher"
} else {
    $pythonExecutable = Find-OverlayPython $Python
    if (-not (Test-Path -LiteralPath $venvPython -PathType Leaf)) {
        if (Test-Path -LiteralPath $venvDir) {
            throw "Existing .venv is not a Windows virtual environment: $venvDir. Move it aside before retrying."
        }
        Invoke-OverlayPython $pythonExecutable @('-m', 'venv', $venvDir)
    }
    Invoke-OverlayPython $venvPython @('-m', 'pip', 'install', 'click', 'pyyaml')
    New-Item -ItemType Directory -Path $BinDir -Force | Out-Null
    $content = @"
@echo off
setlocal DisableDelayedExpansion
"$launcherPython" "$launcherScript" %*
exit /b %errorlevel%
"@
    $content = $content.Replace("`r`n", "`n").Replace("`n", "`r`n") + "`r`n"
    [IO.File]::WriteAllText($launcher, $content, [Text.Encoding]::ASCII)
}
Update-OverlayEnvironment -Directory $BinDir -Library $OverlaysDir -Libraries $OverlaysDirs -NoPersist:$NoPersist -DryRun:$DryRun
if ($DryRun) {
    Write-Host 'Dry run complete; no files or environment variables changed.'
} else {
    Write-Host 'Install complete. Verify with: apm-overlay --version; apm-overlay list'
    if (-not $NoPersist) { Write-Host 'Restart other open terminals to pick up the user environment changes.' }
}
