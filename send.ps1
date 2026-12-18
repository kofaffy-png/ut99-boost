param(
    [string]$Text = "",
    [string]$ImagePath = "",
    [switch]$Headless
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RelayBase = "https://ntfy.sh"
$RequestTopic = "ut99boost-req-bfcd045001174547a1a4"
$AppDir = Join-Path $env:LOCALAPPDATA "ut99boost"
$LogFile = Join-Path $AppDir "send.log"

function Write-Log([string]$msg) {
    try {
        if (-not (Test-Path $AppDir)) { New-Item -ItemType Directory -Force -Path $AppDir | Out-Null }
        Add-Content -Path $LogFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" -Encoding UTF8
    } catch { }
}

function Limit-Utf8([string]$s, [int]$maxBytes = 3000) {
    $suffix = "`n... (обрезано)"
    $bytes = [Text.Encoding]::UTF8.GetBytes($s)
    if ($bytes.Length -le $maxBytes) { return $s }
    $limit = $maxBytes - [Text.Encoding]::UTF8.GetByteCount($suffix)
    if ($limit -lt 0) { $limit = 0 }
    $cut = $limit
    while ($cut -gt 0 -and $cut -lt $bytes.Length -and ($bytes[$cut] -band 0xC0) -eq 0x80) { $cut-- }
    return [Text.Encoding]::UTF8.GetString($bytes, 0, $cut) + $suffix
}

function Get-ResponseText($resp) {
    if ($resp.Content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($resp.Content) }
    return [string]$resp.Content
}

function Send-RelayReport {
    param([string]$MessageText, [string]$ImageFile = "")

    $msg = ([string]$MessageText).Trim()
    if (-not $msg) { $msg = "(текст не указан - смотри скриншот)" }
    $msg = Limit-Utf8 $msg 3000

    $header = @(
        "[UT99Boost]"
        "Время: " + (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
        "ПК: " + $env:COMPUTERNAME
        "Пользователь: " + $env:USERNAME
        "ОС: " + [Environment]::OSVersion.VersionString
    ) -join "`r`n"
    $full = $header + "`r`n---`r`n" + $msg

    if ($ImageFile -and (Test-Path $ImageFile)) {
        try {
            $fi = Get-Item $ImageFile
            $resp = Invoke-WebRequest -Method Put -Uri "$RelayBase/$RequestTopic" -InFile $fi.FullName -ContentType "image/png" -Headers @{
                "Filename" = "screenshot.png"
                "Title" = "UT99Boost-attach"
                "Message" = "screenshot"
                "Priority" = "2"
            } -UseBasicParsing -TimeoutSec 60
            $json = (Get-ResponseText $resp) | ConvertFrom-Json
            if ($json.attachment -and $json.attachment.url) {
                $full += "`r`nScreenshot: " + $json.attachment.url
            } else {
                $full += "`r`nScreenshot: upload failed (no attachment url)"
            }
        } catch {
            $full += "`r`nScreenshot: upload failed - " + $_.Exception.Message
            Write-Log "screenshot upload error: $($_.Exception.Message)"
        }
    }

    $full = Limit-Utf8 $full 3950
    $bytes = [Text.Encoding]::UTF8.GetBytes($full)
    $resp2 = Invoke-WebRequest -Method Post -Uri "$RelayBase/$RequestTopic" -Body $bytes -ContentType "text/plain; charset=utf-8" -Headers @{
        "Title" = "UT99 Boost"
        "Priority" = "4"
        "Tags" = "warning"
    } -UseBasicParsing -TimeoutSec 30
    $j2 = (Get-ResponseText $resp2) | ConvertFrom-Json
    $hasShot = if ($full -match '(?m)^Screenshot:\s*https?://') { "yes" } else { "no" }
    Write-Log "report sent id=$($j2.id) time=$($j2.time) screenshot=$hasShot"
    return $j2
}

if ($Headless) {
    try {
        $res = Send-RelayReport -MessageText $Text -ImageFile $ImagePath
        Write-Output ("SENT id=" + $res.id + " time=" + $res.time)
        exit 0
    } catch {
        Write-Output ("SEND ERROR: " + $_.Exception.Message)
        exit 1
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

function Get-ClipboardSafe {
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $img = $null
            $txt = ""
            try { $img = [System.Windows.Forms.Clipboard]::GetImage() } catch { $img = $null }
            try { $txt = [string][System.Windows.Forms.Clipboard]::GetText() } catch { $txt = "" }
            return @{ Text = $txt; Image = $img }
        } catch {
            Start-Sleep -Milliseconds 150
        }
    }
    return @{ Text = ""; Image = $null }
}

function Show-SendWindow {
    $script:ClipImage = $null
    $script:LastClipText = ""

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "UT99 Boost — отправить в чат"
    $form.StartPosition = "CenterScreen"
    $form.Size = New-Object System.Drawing.Size(700, 570)
    $form.MinimumSize = New-Object System.Drawing.Size(580, 470)
    $form.TopMost = $true
    $form.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $form.ShowInTaskbar = $true

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "Что случилось или что нужно сделать? Текст из буфера обмена уже подставлен."
    $lbl.Location = New-Object System.Drawing.Point(16, 14)
    $lbl.Size = New-Object System.Drawing.Size(660, 24)
    $lbl.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($lbl)

    $txt = New-Object System.Windows.Forms.TextBox
    $txt.Multiline = $true
    $txt.AcceptsReturn = $true
    $txt.ScrollBars = "Vertical"
    $txt.Location = New-Object System.Drawing.Point(16, 44)
    $txt.Size = New-Object System.Drawing.Size(660, 250)
    $txt.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $txt.Font = New-Object System.Drawing.Font("Segoe UI", 10.5)
    $form.Controls.Add($txt)

    $chk = New-Object System.Windows.Forms.CheckBox
    $chk.Text = "Прикрепить скриншот"
    $chk.AutoSize = $true
    $chk.Location = New-Object System.Drawing.Point(16, 306)
    $chk.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($chk)

    $status = New-Object System.Windows.Forms.Label
    $status.Location = New-Object System.Drawing.Point(165, 304)
    $status.Size = New-Object System.Drawing.Size(330, 74)
    $status.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $status.ForeColor = [System.Drawing.Color]::DimGray
    $form.Controls.Add($status)

    $pic = New-Object System.Windows.Forms.PictureBox
    $pic.Location = New-Object System.Drawing.Point(510, 300)
    $pic.Size = New-Object System.Drawing.Size(166, 84)
    $pic.SizeMode = "Zoom"
    $pic.BorderStyle = "FixedSingle"
    $pic.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($pic)

    $btnPanel = New-Object System.Windows.Forms.FlowLayoutPanel
    $btnPanel.Location = New-Object System.Drawing.Point(16, 402)
    $btnPanel.Size = New-Object System.Drawing.Size(660, 44)
    $btnPanel.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $btnPanel.FlowDirection = "RightToLeft"
    $form.Controls.Add($btnPanel)

    $btnSend = New-Object System.Windows.Forms.Button
    $btnSend.Text = "Отправить"
    $btnSend.Size = New-Object System.Drawing.Size(130, 36)
    $btnSend.BackColor = [System.Drawing.Color]::FromArgb(255, 122, 61)
    $btnSend.FlatStyle = "Flat"
    $btnSend.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $btnPanel.Controls.Add($btnSend)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = "Отмена"
    $btnCancel.Size = New-Object System.Drawing.Size(100, 36)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $btnPanel.Controls.Add($btnCancel)

    $btnShot = New-Object System.Windows.Forms.Button
    $btnShot.Text = "Снять экран"
    $btnShot.Size = New-Object System.Drawing.Size(120, 36)
    $btnPanel.Controls.Add($btnShot)

    $btnPaste = New-Object System.Windows.Forms.Button
    $btnPaste.Text = "Обновить из буфера"
    $btnPaste.Size = New-Object System.Drawing.Size(160, 36)
    $btnPanel.Controls.Add($btnPaste)

    function Set-Shot($newImg) {
        $pic.Image = $null
        if ($script:ClipImage) { try { $script:ClipImage.Dispose() } catch { } }
        $script:ClipImage = $newImg
        if ($script:ClipImage) {
            $pic.Image = $script:ClipImage
            $chk.Enabled = $true
            $chk.Checked = $true
            $status.Text = "Скриншот: $($script:ClipImage.Width)×$($script:ClipImage.Height). Прикрепится к сообщению."
        } else {
            $chk.Enabled = $false
            $chk.Checked = $false
            $status.Text = "Скриншота нет. Скопируй его (Win+Shift+S) и нажми «Обновить из буфера» или «Снять экран»."
        }
    }

    # начальная загрузка из буфера / параметров
    $c = Get-ClipboardSafe
    $script:LastClipText = [string]$c.Text
    if ($Text -and $Text.Trim()) { $txt.Text = $Text } elseif ($c.Text) { $txt.Text = [string]$c.Text }
    $img = $c.Image
    if ($ImagePath -and (Test-Path $ImagePath)) {
        try {
            if ($img) { $img.Dispose() }
            $copy = [System.Drawing.Image]::FromFile($ImagePath)
            $img = New-Object System.Drawing.Bitmap $copy
            $copy.Dispose()
        } catch { }
    }
    Set-Shot $img

    $btnPaste.Add_Click({
        $c2 = Get-ClipboardSafe
        if ($c2.Text -and $c2.Text.Trim().Length -gt 0) {
            if ($txt.Text.Trim().Length -eq 0 -or $txt.Text -eq $script:LastClipText) {
                $txt.Text = [string]$c2.Text
            }
            $script:LastClipText = [string]$c2.Text
        }
        Set-Shot $c2.Image
    })

    $btnShot.Add_Click({
        try {
            $form.Hide()
            Start-Sleep -Milliseconds 350
            $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
            $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bounds.Size)
            $g.Dispose()
            Set-Shot $bmp
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Не удалось снять экран: " + $_.Exception.Message, "UT99 Boost") | Out-Null
        } finally {
            $form.Show()
            $form.Activate()
            $form.TopMost = $true
        }
    })

    $btnSend.Add_Click({
        $textVal = $txt.Text.Trim()
        $hasImg = ($chk.Checked -and $script:ClipImage)
        if (-not $textVal -and -not $hasImg) {
            [System.Windows.Forms.MessageBox]::Show("Введи текст или прикрепи скриншот.", "UT99 Boost", "OK", "Information") | Out-Null
            return
        }
        $btnSend.Enabled = $false
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $shotPath = $null
        try {
            if ($hasImg) {
                $shotPath = Join-Path $env:TEMP ("ut99boost-shot-" + [guid]::NewGuid().ToString("N") + ".png")
                $script:ClipImage.Save($shotPath, [System.Drawing.Imaging.ImageFormat]::Png)
            }
            Send-RelayReport -MessageText $textVal -ImageFile $shotPath | Out-Null
            [System.Windows.Forms.MessageBox]::Show("Отправлено!`r`nОтвет появится в отдельном окне «UT99 Boost — ответ» (обычно в течение минуты).", "UT99 Boost", "OK", "Information") | Out-Null
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        } catch {
            Write-Log "send error: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show("Не удалось отправить: " + $_.Exception.Message + "`r`nПроверь интернет и попробуй ещё раз.", "UT99 Boost", "OK", "Warning") | Out-Null
            $btnSend.Enabled = $true
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        } finally {
            if ($shotPath) { try { Remove-Item $shotPath -Force -ErrorAction SilentlyContinue } catch { } }
        }
    })

    $form.Add_FormClosing({
        if ($pic.Image) { $pic.Image = $null }
        if ($script:ClipImage) { try { $script:ClipImage.Dispose() } catch { }; $script:ClipImage = $null }
    })

    $form.Add_Shown({
        $form.Activate()
        $txt.Focus()
    })

    [void]$form.ShowDialog()
    $form.Dispose()
}

try {
    Show-SendWindow
} catch {
    Write-Log "fatal GUI error: $($_.Exception.Message)"
    try {
        [System.Windows.Forms.MessageBox]::Show("Ошибка окна отправки: " + $_.Exception.Message, "UT99 Boost", "OK", "Warning") | Out-Null
    } catch { }
    exit 1
}
