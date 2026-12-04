#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('install', 'start', 'stop', 'status', 'uninstall', 'run')]
    [string]$Action = 'status',
    [ValidateRange(15, 3600)][int]$IntervalSeconds = 30
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$taskName = 'UESTC-Campus-AutoReconnect'
$workerPath = Join-Path $PSScriptRoot 'campus-auto.ps1'
$runtimePath = Join-Path $PSScriptRoot '.runtime'
$powershellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Write-MonitorLog([string]$Message) {
    $path = Join-Path $runtimePath 'reconnect.log'
    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 262144) {
        Move-Item -LiteralPath $path -Destination (Join-Path $runtimePath 'reconnect.previous.log') -Force
    }
    Add-Content -LiteralPath $path -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
}

function Invoke-ConnectionCheck {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $powershellPath
    $info.Arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" connect -Timeout 8' -f (Join-Path $PSScriptRoot 'uestc-srun.ps1')
    $info.WorkingDirectory = $PSScriptRoot
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    try {
        [void]$process.Start()
        # Drain both pipes concurrently. Never persist credentials or raw portal output.
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) {
            $process.Kill()
            $process.WaitForExit()
            return 3
        }
        [void]$stdout.GetAwaiter().GetResult()
        [void]$stderr.GetAwaiter().GetResult()
        return $process.ExitCode
    }
    finally { $process.Dispose() }
}

function Invoke-WatchLoop {
    # Every check starts a fresh CLI process, re-reading config, LAN and WAN addresses.
    $failures = 0
    $previous = -1
    Write-MonitorLog 'START: monitoring campus authentication.'
    while ($true) {
        try { $code = Invoke-ConnectionCheck }
        catch { $code = 3 }
        if ($code -eq 0) {
            $failures = 0
            $delay = $IntervalSeconds
            if ($previous -ne 0) { Write-MonitorLog 'ONLINE: campus authentication is active.' }
        }
        else {
            $failures++
            $delay = [int][Math]::Min(300, $IntervalSeconds * [Math]::Pow(2, [Math]::Min($failures - 1, 5)))
            Write-MonitorLog "RETRY: exit=$code; next check in $delay seconds."
        }
        $previous = $code
        Start-Sleep -Seconds $delay
    }
}

function Get-OwnedTask {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        $expected = '-File "{0}" run ' -f $workerPath
        if (@($task.Actions).Count -ne 1 -or -not $task.Actions[0].Arguments.Contains($expected)) {
            throw 'A task with the same name belongs to another location. No changes made.'
        }
    }
    return $task
}

try {
    if ($Action -eq 'run') {
        [void](New-Item -ItemType Directory -Path $runtimePath -Force)
        $lock = $null
        try {
            # OS releases this lock even if Task Scheduler terminates the process.
            try { $lock = [IO.File]::Open((Join-Path $runtimePath 'monitor.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
            catch [IO.IOException] { exit 0 }
            Invoke-WatchLoop
        }
        finally { if ($lock) { $lock.Dispose() } }
        exit 0
    }

    $task = Get-OwnedTask
    switch ($Action) {
        'install' {
            if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot '.env'))) {
                throw 'Create .env with SRUN_USERNAME and SRUN_PASSWORD first.'
            }
            if ($task) { Stop-ScheduledTask -TaskName $taskName }
            $arguments = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" run -IntervalSeconds {1}' -f $workerPath, $IntervalSeconds
            $taskAction = New-ScheduledTaskAction -Execute $powershellPath -Argument $arguments -WorkingDirectory $PSScriptRoot
            $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
            $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
            $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
            [void](Register-ScheduledTask -TaskName $taskName -Action $taskAction -Trigger $trigger -Principal $principal -Settings $settings -Force)
            Start-ScheduledTask -TaskName $taskName
            Write-Host "Installed and started. Check interval: $IntervalSeconds seconds. Starts at Windows sign-in."
        }
        'start' {
            if (-not $task) { throw 'Run enable-auto.cmd first.' }
            Start-ScheduledTask -TaskName $taskName
            Write-Host 'Background monitor started.'
        }
        'stop' {
            if ($task) { Stop-ScheduledTask -TaskName $taskName }
            Write-Host 'Monitor stopped. It will start again at the next Windows sign-in.'
        }
        'uninstall' {
            if ($task) {
                Stop-ScheduledTask -TaskName $taskName
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
            }
            Write-Host 'Automatic reconnect disabled and startup task removed.'
        }
        'status' {
            if ($task) { Write-Host "Task state: $($task.State)" }
            else { Write-Host 'Automatic reconnect is not installed.' }
            $log = Join-Path $runtimePath 'reconnect.log'
            if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 12 }
        }
    }
}
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
