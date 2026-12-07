#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

# Import only the environment helpers so persistence can be tested without
# executing installation or touching the real user environment.
$tokens = $null
$parseErrors = $null
$installer = Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\local-install.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($installer, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors) { throw ($parseErrors -join "`n") }
$helpers = @('Add-OverlayBinToPath', 'Get-OverlayLongPath', 'ConvertTo-OverlayLauncherPath', 'Get-OverlayEnvironment', 'Set-OverlayEnvironment', 'Update-OverlayEnvironment')
foreach ($node in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    if ($node.Name -in $helpers) { Invoke-Expression $node.Extent.Text }
}

$script:values = @{
    'Process:Path' = 'C:\machine;C:\user'
    'User:Path' = 'C:\user'
    'Process:APM_OVERLAYS_DIRS' = 'C:\old plural'
    'User:APM_OVERLAYS_DIRS' = 'C:\old plural'
}
$script:writes = 0
function Get-OverlayEnvironment {
    param($Name, $Target)
    return $script:values["${Target}:$Name"]
}
function Set-OverlayEnvironment {
    param($Name, $Value, $Target)
    $script:writes++
    $script:values["${Target}:$Name"] = $Value
}
function Assert-Equal {
    param($Actual, $Expected)
    if ($Actual -cne $Expected) { throw "Expected '$Expected', got '$Actual'" }
}

Update-OverlayEnvironment -Directory 'C:\overlay bin' -Library 'C:\singular'
Assert-Equal $values['User:Path'] 'C:\overlay bin;C:\user'
Assert-Equal $values['Process:Path'] 'C:\overlay bin;C:\machine;C:\user'
Assert-Equal $values['User:APM_OVERLAYS_DIRS'] $null
Assert-Equal $values['User:APM_OVERLAYS_DIR'] 'C:\singular'

Update-OverlayEnvironment -Directory 'c:\OVERLAY BIN\' -Libraries 'C:\first;C:\second'
Assert-Equal $values['User:Path'] 'C:\overlay bin;C:\user'
Assert-Equal $values['User:APM_OVERLAYS_DIRS'] 'C:\first;C:\second'
Assert-Equal $values['Process:APM_OVERLAYS_DIR'] $null
Assert-Equal $values['User:APM_OVERLAYS_DIR'] $null

Update-OverlayEnvironment -Directory 'C:\session bin' -Library 'C:\session' -NoPersist
Assert-Equal $values['User:Path'] 'C:\overlay bin;C:\user'
Assert-Equal $values['User:APM_OVERLAYS_DIRS'] 'C:\first;C:\second'
Assert-Equal $values['Process:APM_OVERLAYS_DIR'] 'C:\session'
Assert-Equal $values['Process:APM_OVERLAYS_DIRS'] $null

Update-OverlayEnvironment -Directory 'C:\session bin' -Library 'C:\fallback' -Libraries ';;' -NoPersist
Assert-Equal $values['Process:APM_OVERLAYS_DIR'] 'C:\fallback'
$before = $writes
Update-OverlayEnvironment -Directory 'C:\dry run' -Libraries 'C:\dry' -DryRun
Assert-Equal $writes $before

$unicodeLocal = "C:\Users\Jos$([char]0xE9)\AppData\Local"
Assert-Equal (ConvertTo-OverlayLauncherPath "$($unicodeLocal.ToUpperInvariant())\Programs\100%\python.exe" "$unicodeLocal\") '%LOCALAPPDATA%\Programs\100%%\python.exe'
Assert-Equal (ConvertTo-OverlayLauncherPath 'C:\Local2\tool' 'C:\Local') 'C:\Local2\tool'
$rejected = $false
try { ConvertTo-OverlayLauncherPath "C:\caf$([char]0xE9)\tool" $unicodeLocal } catch { $rejected = $_.Exception.Message -match 'non-ASCII' }
if (-not $rejected) { throw 'Non-ASCII path outside LOCALAPPDATA was not rejected' }
Write-Host 'Environment tests passed'
