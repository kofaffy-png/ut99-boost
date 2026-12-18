param(
    [switch]$Once,
    [switch]$DryRun,
    [string]$StateDir = "",
    [int]$IntervalSec = 4
)

try { $Host.UI.RawUI.WindowTitle = "UT99 Boost: ожидание ответа (не закрывать)" } catch { }

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RelayBase = "https://ntfy.sh"
$ReplyTopic = "ut99boost-rep-72e1c6564c9d44d8a438"
if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA "ut99boost" }
if (-not (Test-Path $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }
$StateFile = Join-Path $StateDir "reply-state.json"
$LogFile = Join-Path $StateDir "reply-watch.log"

function Write-Log([string]$msg) {
    try {
        Add-Content -Path $LogFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" -Encoding UTF8
    } catch { }
}

function Get-ResponseText($resp) {
    if ($resp.Content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($resp.Content) }
    return [string]$resp.Content
}

$mutex = $null
if (-not $Once) {
    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($true, "Local\UT99BoostReplyWatcher", [ref]$createdNew)
    if (-not $createdNew) {
        Write-Log "another reply watcher is already running, exit"
        exit 0
    }
}

$state = $null
if (Test-Path $StateFile) {
    try { $state = (Get-Content $StateFile -Raw -Encoding UTF8) | ConvertFrom-Json } catch { $state = $null }
}
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
if (-not $state -or $null -eq $state.lastTime) {
    $state = [pscustomobject]@{ lastTime = $now; seenIds = @() }
    try { $state | ConvertTo-Json -Depth 5 | Set-Content -Path $StateFile -Encoding UTF8 } catch { }
}

$script:lastTime = [long]$state.lastTime
$script:seenIds = New-Object System.Collections.Generic.List[string]
if ($state.seenIds) { foreach ($sid in @($state.seenIds)) { [void]$script:seenIds.Add([string]$sid) } }

function Save-State {
    try {
        $obj = [pscustomobject]@{
            lastTime = $script:lastTime
            seenIds  = @($script:seenIds | Select-Object -Last 100)
        }
        $obj | ConvertTo-Json -Depth 5 | Set-Content -Path $StateFile -Encoding UTF8
    } catch { }
}

$script:WinFormsReady = $false
function Show-ReplyWindow([string]$ReplyText) {
    if (-not $script:WinFormsReady) {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        [System.Windows.Forms.Application]::EnableVisualStyles()
        $script:WinFormsReady = $true
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "UT99 Boost — ответ"
    $form.StartPosition = "CenterScreen"
    $form.Size = New-Object System.Drawing.Size(720, 500)
    $form.MinimumSize = New-Object System.Drawing.Size(500, 340)
    $form.TopMost = $true
    $form.ShowInTaskbar = $true
    $form.Font = New-Object System.Drawing.Font("Segoe UI", 10)

    $top = New-Object System.Windows.Forms.Label
    $top.Text = "Ответ от помощника UT99 Boost:"
    $top.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $top.Location = New-Object System.Drawing.Point(14, 12)
    $top.Size = New-Object System.Drawing.Size(680, 26)
    $top.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($top)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = "Vertical"
    $box.WordWrap = $true
    $box.BackColor = [System.Drawing.Color]::White
    $box.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $box.Location = New-Object System.Drawing.Point(14, 44)
    $box.Size = New-Object System.Drawing.Size(680, 365)
    $box.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $box.Text = $ReplyText
    $form.Controls.Add($box)

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Location = New-Object System.Drawing.Point(14, 418)
    $panel.Size = New-Object System.Drawing.Size(680, 40)
    $panel.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $panel.FlowDirection = "RightToLeft"
    $form.Controls.Add($panel)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = "Понятно"
    $ok.Size = New-Object System.Drawing.Size(130, 34)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $panel.Controls.Add($ok)

    $copy = New-Object System.Windows.Forms.Button
    $copy.Text = "Скопировать"
    $copy.Size = New-Object System.Drawing.Size(130, 34)
    $panel.Controls.Add($copy)
    $copy.Add_Click({
        try {
            [System.Windows.Forms.Clipboard]::SetText($box.Text)
            $copy.Text = "Скопировано"
        } catch { }
    })

    $form.AcceptButton = $ok
    $form.CancelButton = $ok

    # текст ответа сразу кладём в буфер обмена, чтобы его можно было вставить без лишних действий
    try { [System.Windows.Forms.Clipboard]::SetText($ReplyText) } catch { }

    try { [System.Media.SystemSounds]::Exclamation.Play() } catch { }

    $form.Add_Shown({
        $form.Activate()
        $form.TopMost = $true
        try { [System.Windows.Forms.Clipboard]::SetText($box.Text) } catch { }
        $box.SelectionStart = 0
        $box.SelectionLength = 0
        $box.Focus()
    })

    [void]$form.ShowDialog()
    $form.Dispose()
}

function Get-NewReplies {
    $url = "$RelayBase/$ReplyTopic/json?poll=1&since=$($script:lastTime)"
    $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 25
    $raw = Get-ResponseText $resp
    $items = @()
    foreach ($line in ($raw -split "`n")) {
        $line = $line.Trim()
        if (-not $line) { continue }
        try { $items += ($line | ConvertFrom-Json) } catch { }
    }
    $out = @()
    foreach ($it in $items) {
        if ($it.event -ne "message") { continue }
        $title = [string]$it.title
        $msg = [string]$it.message
        $isReply = ($title -like "UT99 Boost reply*") -or ($msg -match '^\[UT99Boost-reply\]')
        if (-not $isReply) { continue }
        if ($script:seenIds.Contains([string]$it.id)) { continue }
        $out += $it
    }
    return @($out | Sort-Object time)
}

function Process-Pending {
    $new = @(Get-NewReplies)
    foreach ($it in $new) {
        $text = [string]$it.message
        if ($text -match '^\[UT99Boost-reply\]\s*') { $text = $text -replace '^\[UT99Boost-reply\]\s*', '' }
        if (-not $text.Trim()) { $text = "(пустое сообщение)" }
        Write-Log "new reply id=$($it.id) title=$($it.title) len=$($text.Length)"
        if ($DryRun) {
            Write-Output ("WOULD SHOW [" + $it.title + "]: " + $text)
        } else {
            Show-ReplyWindow -ReplyText $text
        }
        if (-not $script:seenIds.Contains([string]$it.id)) { [void]$script:seenIds.Add([string]$it.id) }
        if ([long]$it.time -gt $script:lastTime) { $script:lastTime = [long]$it.time }
        Save-State
    }
}

Write-Log "reply watcher started, lastTime=$($script:lastTime), dryRun=$DryRun, once=$Once"

while ($true) {
    try {
        Process-Pending
    } catch {
        Write-Log "poll error: $($_.Exception.Message)"
    }
    if ($Once) { break }
    Start-Sleep -Seconds $IntervalSec
}
