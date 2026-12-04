# Offline tests: load definitions through the parser without executing the CLI.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'uestc-srun.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'PowerShell parse failed' }
foreach ($node in $ast.EndBlock.Statements) {
    if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        Invoke-Expression $node.Extent.Text
    }
}
function Assert-Equal($Actual, $Expected) {
    if ($Actual -ne $Expected) { throw "Expected $Expected, got $Actual" }
}
$script:Calls = 0
function Invoke-PortalRequest($Endpoint, $Parameters) {
    $script:Calls++
    if ($Endpoint -eq '/cgi-bin/rad_user_info') {
        Assert-Equal $Parameters.Count 0
        return [pscustomobject]@{ error = 'not_online_error'; online_ip = '0.0.0.0' }
    }
    Assert-Equal $Parameters[1][1] ''
    return [pscustomobject]@{ client_ip = '10.20.1.166' }
}
Assert-Equal (Find-PortalAddress) '10.20.1.166'
Assert-Equal $script:Calls 2
function Invoke-PortalRequest { return [pscustomobject]@{ online_ip = '10.20.1.166' } }
Assert-Equal (Find-PortalAddress) '10.20.1.166'
function Invoke-PortalRequest { return [pscustomobject]@{ error = 'not_online_error' } }
$failed = $false
try { Find-PortalAddress } catch { $failed = $true }
Assert-Equal $failed $true

# Exercise the full status setup with an explicit WAN IP and automatic LAN binding.
$Action = 'status'; $Username = ''; $Ip = '10.20.1.166'; $BindIp = ''
$Server = 'http://10.253.0.235'
function Read-LocalConfig { return @{} }
function Find-CampusAddress { return [System.Net.IPAddress]::Parse('192.168.0.156') }
function Test-Online {
    Assert-Equal $script:CampusIp '10.20.1.166'
    Assert-Equal $script:BindEndPoint.Address.ToString() '192.168.0.156'
    return $true
}
# Prevent the test runner's optional configuration from affecting this fixture.
$savedBind = $env:SRUN_BIND_IP
try {
    $env:SRUN_BIND_IP = ''
    Assert-Equal (Invoke-Main) 0
} finally { $env:SRUN_BIND_IP = $savedBind }
Write-Host 'Router support tests passed.'
