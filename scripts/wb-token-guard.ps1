[CmdletBinding()]
param(
    [string]$ProxyHealthUrl = 'http://127.0.0.1:19090/health',
    [ValidateRange(1, 60)]
    [int]$ThresholdDays = 5,
    [ValidateRange(1, 30)]
    [int]$CriticalDays = 2,
    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'NGL\wb-token-guard.log'),
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'NGL\wb-token-guard-state.json'),
    [ValidateRange(1, 30)]
    [int]$HealthTimeoutSeconds = 5,
    [ValidateRange(1, 120)]
    [int]$DialogMinutes = 10,
    [switch]$DryRun,
    [switch]$Test,
    [switch]$ForceAlert,
    [switch]$NoSelfHeal,
    [string]$RepairScript = (Join-Path $PSScriptRoot 'repair-wb-channel.ps1')
)

# Single-pass guard. Task Scheduler owns the cadence; no loop here.
# 分级告警：仅在跨档时弹窗，避免每天骚扰。
$ErrorActionPreference = 'Stop'

$MaxLogBytes = 1048576

function Write-GuardLog {
    param(
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level,
        [string]$Event,
        [string]$Detail = ''
    )

    try {
        $logDirectory = Split-Path -Parent $LogPath
        if (-not [string]::IsNullOrWhiteSpace($logDirectory) -and -not (Test-Path -LiteralPath $logDirectory)) {
            New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
        }

        if ((Test-Path -LiteralPath $LogPath) -and
            ((Get-Item -LiteralPath $LogPath).Length -ge $MaxLogBytes)) {
            $rolledPath = "$LogPath.1"
            if (Test-Path -LiteralPath $rolledPath) {
                Remove-Item -LiteralPath $rolledPath -Force
            }
            Move-Item -LiteralPath $LogPath -Destination $rolledPath -Force
        }

        $line = '{0} [{1}] {2} {3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Event, $Detail
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
    catch {
        # Logging must never take the guard down.
    }
}

function Get-HealthSnapshot {
    try {
        $response = Invoke-WebRequest -Uri $ProxyHealthUrl -UseBasicParsing -TimeoutSec $HealthTimeoutSeconds -ErrorAction Stop
        if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
            return $null
        }
        return ($response.Content | ConvertFrom-Json)
    }
    catch {
        Write-GuardLog -Level 'WARN' -Event 'proxy_unreachable' -Detail $_.Exception.GetType().Name
        return $null
    }
}

function Read-GuardState {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return @{ lastBucket = -1; lastAlertAt = $null }
    }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $bucket = -1
        if ($null -ne $raw.lastBucket) { $bucket = [int]$raw.lastBucket }
        $lastAlert = $null
        if (-not [string]::IsNullOrWhiteSpace([string]$raw.lastAlertAt)) {
            $lastAlert = [string]$raw.lastAlertAt
        }
        return @{ lastBucket = $bucket; lastAlertAt = $lastAlert }
    }
    catch {
        return @{ lastBucket = -1; lastAlertAt = $null }
    }
}

function Write-GuardState {
    param(
        [string]$Path,
        [int]$Bucket,
        [string]$AlertAt
    )

    try {
        $directory = Split-Path -Parent $Path
        if (-not [string]::IsNullOrWhiteSpace($directory) -and -not (Test-Path -LiteralPath $directory)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
        $payload = [ordered]@{
            lastBucket  = $Bucket
            lastAlertAt = $AlertAt
            updatedAt   = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        }
        $payload | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $Path -Encoding UTF8
    }
    catch {
        Write-GuardLog -Level 'WARN' -Event 'state_write_failed' -Detail $_.Exception.GetType().Name
    }
}

function Show-TokenAlert {
    param(
        [string]$Title,
        [string]$Message,
        [int]$AutoCloseMinutes,
        [string]$AccentColor = '#2F6FED'
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = $Title
    $form.Width = 520
    $form.Height = 300
    $form.StartPosition = 'CenterScreen'
    $form.TopMost = $true
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::White

    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Top'
    $bar.Height = 6
    $bar.BackColor = [System.Drawing.ColorTranslator]::FromHtml($AccentColor)
    $form.Controls.Add($bar)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Message
    $label.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
    $label.ForeColor = [System.Drawing.Color]::FromArgb(32, 36, 44)
    $label.AutoSize = $false
    $label.Left = 24
    $label.Top = 26
    $label.Width = 470
    $label.Height = 180
    $form.Controls.Add($label)

    $button = New-Object System.Windows.Forms.Button
    $button.Text = '知道了'
    $button.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
    $button.Width = 110
    $button.Height = 34
    $button.Left = $form.ClientSize.Width - 134
    $button.Top = $form.ClientSize.Height - 52
    $button.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($button)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = ('本窗口 {0} 分钟后自动关闭' -f $AutoCloseMinutes)
    $hint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
    $hint.ForeColor = [System.Drawing.Color]::FromArgb(128, 134, 148)
    $hint.AutoSize = $true
    $hint.Left = 24
    $hint.Top = $form.ClientSize.Height - 44
    $form.Controls.Add($hint)

    $form.AcceptButton = $button
    $form.Add_Shown({ $form.Activate() })

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = [int]([Math]::Max(1, $AutoCloseMinutes) * 60000)
    $timer.Add_Tick({ $form.Close() })
    $timer.Start()

    try {
        [void]$form.ShowDialog()
    }
    finally {
        $timer.Stop()
        $timer.Dispose()
        $form.Dispose()
    }
}

function Get-ExpiryText {
    param($Exp)

    if ($null -eq $Exp) { return '未知' }
    try {
        $value = [double]$Exp
        if ($value -lt 100000000000) {
            return ([DateTimeOffset]::FromUnixTimeSeconds([int64]$value)).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
        }
        return ([DateTimeOffset]::FromUnixTimeMilliseconds([int64]$value)).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    }
    catch {
        return '未知'
    }
}

Write-GuardLog -Level 'INFO' -Event 'guard_started'

if ($Test) {
    $sample = "这是一条测试提醒，用来确认弹窗能正常显示。`n`n正式运行时，只有在 WorkBuddy 通道 token 剩余不足 $ThresholdDays 天时才会弹出本窗口。`n`n窗口会在设定时间后自动关闭。"
    Show-TokenAlert -Title 'WorkBuddy 通道提醒（测试）' -Message $sample -AutoCloseMinutes $DialogMinutes -AccentColor '#2F6FED'
    Write-GuardLog -Level 'INFO' -Event 'test_dialog_shown'
    exit 0
}

$snapshot = Get-HealthSnapshot
$bucket = 0
$days = $null
$expiryText = '未知'
$detail = ''

if ($null -eq $snapshot) {
    $bucket = 10
    $detail = 'proxy_unreachable'
}
else {
    if ($null -ne $snapshot.token_exp) { $expiryText = Get-ExpiryText -Exp $snapshot.token_exp }
    if ($null -ne $snapshot.days_remaining) { $days = [double]$snapshot.days_remaining }

    if ($snapshot.has_token -ne $true -or $snapshot.expired -eq $true) {
        $bucket = 3
    }
    elseif ($null -eq $days) {
        $bucket = 3
    }
    elseif ($days -le 0) {
        $bucket = 3
    }
    elseif ($days -lt $CriticalDays) {
        $bucket = 2
    }
    elseif ($days -lt $ThresholdDays) {
        $bucket = 1
    }
    else {
        $bucket = 0
    }
    $detail = ('days={0};exp={1};state={2};last_error={3}' -f $days, $expiryText, $snapshot.state, $snapshot.last_error)
}

Write-GuardLog -Level 'INFO' -Event 'guard_evaluated' -Detail ('bucket={0};{1}' -f $bucket, $detail)

# Self-heal: try the shared repair routine before waking Angus up.
if (-not $NoSelfHeal -and -not $DryRun -and $bucket -ge 2 -and $bucket -ne 10 -and (Test-Path -LiteralPath $RepairScript)) {
    try {
        $heal = & $RepairScript -AllowLaunch -Quiet
        if ($null -ne $heal -and $heal.Ok) {
            Write-GuardLog -Level 'INFO' -Event 'self_heal_succeeded' -Detail ('bucket={0};reason={1}' -f $bucket, $heal.Reason)
            $bucket = 0
            $snapshot = Get-HealthSnapshot
            if ($null -ne $snapshot -and $null -ne $snapshot.days_remaining) { $days = [double]$snapshot.days_remaining }
            $detail = 'self_healed'
        }
        else {
            $healReason = 'no_result'
            if ($null -ne $heal) { $healReason = [string]$heal.Reason }
            Write-GuardLog -Level 'WARN' -Event 'self_heal_failed' -Detail ('bucket={0};reason={1}' -f $bucket, $healReason)
        }
    }
    catch {
        Write-GuardLog -Level 'WARN' -Event 'self_heal_error' -Detail $_.Exception.GetType().Name
    }
}

$state = Read-GuardState -Path $StatePath
$shouldAlert = $false
$now = Get-Date

if ($ForceAlert) {
    $shouldAlert = $true
}
elseif ($bucket -gt 0) {
    if ($bucket -ne $state.lastBucket) {
        $shouldAlert = $true
    }
    elseif ($bucket -ge 2 -and -not [string]::IsNullOrWhiteSpace($state.lastAlertAt)) {
        try {
            $last = [DateTime]::Parse($state.lastAlertAt)
            if (($now - $last).TotalDays -ge 1) { $shouldAlert = $true }
        }
        catch {
            $shouldAlert = $true
        }
    }
}

if ($shouldAlert -and $DryRun) {
    Write-GuardLog -Level 'WARN' -Event 'alert_suppressed_dry_run' -Detail ('bucket={0}' -f $bucket)
    $shouldAlert = $false
}

if ($shouldAlert) {
    $title = 'WorkBuddy 通道提醒'
    $accent = '#2F6FED'
    $message = ''

    if ($bucket -eq 10) {
        $accent = '#D64545'
        $title = 'WorkBuddy 通道异常'
        $message = "本地代理（127.0.0.1:19090）当前无法访问。`n`n这通常表示代理进程没有运行，NGL 的 WorkBuddy 通道会全部不可用。`n`n处理方式：在开始菜单搜索「任务计划程序」，手动运行 WorkBuddyProxy 任务；或直接双击桌面「一键修复WB通道」。"
    }
    elseif ($bucket -eq 3) {
        $accent = '#D64545'
        $title = 'WorkBuddy 通道已中断'
        $message = "WorkBuddy 通道的登录凭证（token）已经过期或缺失。`n`n到期时间：$expiryText`n`nNGL 的四个 WorkBuddy 模型现在应该都不通。处理方式：`n1. 右下角托盘右键 WorkBuddy，选择「退出」`n2. 双击桌面「一键修复WB通道」`n3. 等脚本自己跑完（约 1 分钟）"
    }
    elseif ($bucket -eq 2) {
        $accent = '#E08A00'
        $title = 'WorkBuddy 通道即将到期（加急）'
        $message = "WorkBuddy 通道的登录凭证（token）只剩 $([Math]::Round($days, 1)) 天。`n`n到期时间：$expiryText`n`n到期后 NGL 的四个 WorkBuddy 模型会全部中断。建议今天内处理：`n1. 右下角托盘右键 WorkBuddy，选择「退出」`n2. 双击桌面「一键修复WB通道」`n3. 重启后自动续 30 天"
    }
    else {
        $message = "WorkBuddy 通道的登录凭证（token）还剩 $([Math]::Round($days, 1)) 天。`n`n到期时间：$expiryText`n`n到期后 NGL 的四个 WorkBuddy 模型会全部中断，需要人工重启一次。建议这两天抽空处理：`n1. 右下角托盘右键 WorkBuddy，选择「退出」`n2. 双击桌面「一键修复WB通道」`n3. 重启后自动续 30 天，约 1 分钟"
    }

    Write-GuardLog -Level 'WARN' -Event 'alert_shown' -Detail ('bucket={0};days={1}' -f $bucket, $days)
    Show-TokenAlert -Title $title -Message $message -AutoCloseMinutes $DialogMinutes -AccentColor $accent
    Write-GuardState -Path $StatePath -Bucket $bucket -AlertAt ($now.ToString('yyyy-MM-dd HH:mm:ss'))
}
else {
    if ($bucket -eq 0) {
        Write-GuardState -Path $StatePath -Bucket 0 -AlertAt ''
    }
    else {
        $previousAlert = ''
        if (-not [string]::IsNullOrWhiteSpace($state.lastAlertAt)) { $previousAlert = $state.lastAlertAt }
        Write-GuardState -Path $StatePath -Bucket $bucket -AlertAt $previousAlert
    }
    Write-GuardLog -Level 'INFO' -Event 'no_alert_needed' -Detail ('bucket={0}' -f $bucket)
}

Write-GuardLog -Level 'INFO' -Event 'guard_completed'
exit 0
