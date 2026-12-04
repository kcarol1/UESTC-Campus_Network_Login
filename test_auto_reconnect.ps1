$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'campus-auto.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($node in $ast.EndBlock.Statements) {
    if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        Invoke-Expression $node.Extent.Text
    }
}
$IntervalSeconds = 30
$script:checks = 0
$script:delays = @()
$script:messages = @()
function Invoke-ConnectionCheck {
    $script:checks++
    # Failed login, unreachable portal, recovered, still online.
    if ($script:checks -eq 1) { return 1 }
    if ($script:checks -eq 2) { throw 'Network unreachable' }
    return 0
}
function Write-MonitorLog([string]$Message) { $script:messages += $Message }
function Start-Sleep([int]$Seconds) {
    $script:delays += $Seconds
    if ($script:checks -eq 4) { throw 'TEST_COMPLETE' }
}
try { Invoke-WatchLoop }
catch { if ($_.Exception.Message -ne 'TEST_COMPLETE') { throw } }
if (($script:delays -join ',') -ne '30,60,30,30') { throw 'Retry backoff/recovery failed' }
if (@($script:messages | Where-Object { $_ -like 'ONLINE:*' }).Count -ne 1) { throw 'Repeated online log or missing recovery' }
if (@($script:messages | Where-Object { $_ -like 'RETRY:*' }).Count -ne 2) { throw 'Retry log failed' }
Write-Host 'Auto reconnect tests passed: failures, network exception, recovery, quiet online checks.'
