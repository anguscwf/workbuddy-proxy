[CmdletBinding()]
param(
    [string]$ProxyHealthUrl = 'http://127.0.0.1:19090/health',
    [int]$CdpPort = 9222,
    [string]$ProjectDir = 'C:\Users\anguscui\projects\workbuddy-proxy',
    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'NGL\wb-token-guard.log'),
    [ValidateRange(5, 180)]
    [int]$PortWaitSeconds = 60,
    [switch]$AllowLaunch,
    [switch]$Quiet
)

# Single shared repair routine. Guard and the desktop VBS both call this.
# Never starts cmd.exe / batch files; never kills a running WorkBuddy.
$ErrorActionPreference = 'Stop'

function Write-RepairLog {
    param([string]$Level, [string]$Event, [string]$Detail = '')
    try {
        $dir = Split-Path -Parent $LogPath
        if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $line = '{0} [{1}] {2} {3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Event, $Detail
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
    catch { }
}

function Get-HealthSnapshot {
    try {
        $r = Invoke-WebRequest -Uri $ProxyHealthUrl -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
        if ([int]$r.StatusCode -lt 200 -or [int]$r.StatusCode -ge 300) { return $null }
        return ($r.Content | ConvertFrom-Json)
    }
    catch { return $null }
}

function Test-CdpPort {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect('127.0.0.1', $CdpPort, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1200, $false)) { return $false }
        $client.EndConnect($ar)
        return $true
    }
    catch { return $false }
    finally { $client.Close() }
}

function Get-WbProcess {
    return @(Get-Process -Name 'WorkBuddy*' -ErrorAction SilentlyContinue)
}

function Invoke-Extract {
    $py = Join-Path $ProjectDir '.venv\Scripts\python.exe'
    $script = Join-Path $ProjectDir 'extract_token.py'
    if (-not (Test-Path -LiteralPath $py) -or -not (Test-Path -LiteralPath $script)) { return $false }
    try {
        $null = & $py $script --port $CdpPort --save 2>&1
        return ($LASTEXITCODE -eq 0)
    }
    catch { return $false }
}

function Invoke-LaunchWb {
    $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $vbs = Join-Path $ProjectDir 'scripts\launch-wb-debug.vbs'
    if (-not (Test-Path -LiteralPath $wscript) -or -not (Test-Path -LiteralPath $vbs)) { return $false }
    try {
        & $wscript //nologo $vbs | Out-Null
        return $true
    }
    catch { return $false }
}

function Wait-CdpPort {
    $deadline = (Get-Date).AddSeconds($PortWaitSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-CdpPort) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Test-Recovered {
    # The proxy hot-reloads data/token.json every 10 seconds.
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $h = Get-HealthSnapshot
        if ($null -ne $h -and $h.state -eq 'ready' -and $h.has_token -eq $true -and $h.expired -ne $true) { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}

$ok = $false
$reason = 'unknown'
Write-RepairLog -Level 'INFO' -Event 'repair_started' -Detail ('allow_launch={0};quiet={1}' -f [bool]$AllowLaunch, [bool]$Quiet)

try {
    if (Test-CdpPort) {
        Write-RepairLog -Level 'INFO' -Event 'repair_cdp_ready'
        if (Invoke-Extract) {
            $ok = Test-Recovered
            if ($ok) { $reason = 'extract_token_with_existing_cdp' }
            else { $reason = 'extract_ok_but_proxy_not_recovered' }
        }
        else { $reason = 'extract_token_failed' }
    }
    elseif (@(Get-WbProcess).Count -gt 0) {
        # WorkBuddy is running without the debug port (typically after an
        # automatic upgrade). Never terminate the user's client here.
        $reason = 'wb_running_without_cdp_manual_restart_required'
        Write-RepairLog -Level 'WARN' -Event 'repair_blocked' -Detail $reason
    }
    elseif ($AllowLaunch) {
        Write-RepairLog -Level 'INFO' -Event 'repair_launching_wb'
        if (Invoke-LaunchWb -and (Wait-CdpPort)) {
            Start-Sleep -Seconds 3
            if (Invoke-Extract) {
                $ok = Test-Recovered
                if ($ok) { $reason = 'launched_wb_and_extracted_token' }
                else { $reason = 'launch_ok_but_proxy_not_recovered' }
            }
            else { $reason = 'launch_ok_but_extract_failed' }
        }
        else { $reason = 'launch_failed_or_cdp_timeout' }
    }
    else {
        $reason = 'wb_not_running_launch_not_allowed'
    }
}
catch {
    $reason = 'exception:' + $_.Exception.GetType().Name
    Write-RepairLog -Level 'ERROR' -Event 'repair_exception' -Detail $reason
}

Write-RepairLog -Level $(if ($ok) { 'INFO' } else { 'WARN' }) -Event 'repair_finished' -Detail ('ok={0};reason={1}' -f $ok, $reason)

if (-not $Quiet) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        if ($ok) {
            [void][System.Windows.Forms.MessageBox]::Show('通道已恢复，NGL 模型可以正常使用了。', '修复 WB 模型通道', 'OK', 'Information')
        }
        else {
            [void][System.Windows.Forms.MessageBox]::Show('未能自动修复：' + $reason + "`n`n若 WorkBuddy 正在运行，请先从右下角托盘选择「退出」，再双击本文件重试。", '修复 WB 模型通道', 'OK', 'Warning')
        }
    }
    catch { }
}

return [pscustomobject]@{ Ok = $ok; Reason = $reason }
