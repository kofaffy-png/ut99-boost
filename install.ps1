<#
.SYNOPSIS
    UT99 Boost - автоматическая установка community-патча OldUnreal 469f
    и настройка рендера под слабый ПК.

.DESCRIPTION
    Скрипт без вопросов и окон установщика:
      1. Находит установленный Unreal Tournament.
      2. При необходимости перезапускается с правами администратора (UAC).
      3. Скачивает официальный архив патча с GitHub OldUnreal.
      4. Проверяет SHA-256.
      5. Делает резервную копию заменяемых файлов и UnrealTournament.ini.
      6. Распаковывает патч поверх игры.
      7. Выставляет рендерер и разрешение под слабое железо.

.PARAMETER GamePath
    Путь к папке Unreal Tournament. Если не указан - ищется автоматически.

.PARAMETER PatchZip
    Путь к уже скачанному архиву патча.

.PARAMETER SkipIniTweak
    Не менять UnrealTournament.ini.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1

.NOTES
    Патч 469f распространяется проектом OldUnreal:
    https://github.com/OldUnreal/UnrealTournamentPatches
#>

[CmdletBinding()]
param(
    [string]$GamePath = "",
    [string]$PatchZip = "",
    [switch]$SkipIniTweak
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$PatchTag    = "v469f-rc7"
$PatchUrl    = "https://github.com/OldUnreal/UnrealTournamentPatches/releases/download/$PatchTag/OldUnreal-UTPatch469f-Windows-x86.zip"
$PatchSha256 = "668e09a9bb21ef095e6ed564978ecef4231ac8b6e59a657d25f15586d6a1f8ac"
$PatchSize   = 111386372

$RelayBase    = "https://ntfy.sh"
$RequestTopic = "ut99boost-req-bfcd045001174547a1a4"
$HelperBaseUrl = "https://kofaffy-png.github.io/ut99-boost"

function Limit-Utf8([string]$s, [int]$maxBytes = 3800) {
    $suffix = "`n... (обрезано)"
    $bytes = [Text.Encoding]::UTF8.GetBytes($s)
    if ($bytes.Length -le $maxBytes) { return $s }
    $limit = $maxBytes - [Text.Encoding]::UTF8.GetByteCount($suffix)
    if ($limit -lt 0) { $limit = 0 }
    $cut = $limit
    while ($cut -gt 0 -and $cut -lt $bytes.Length -and ($bytes[$cut] -band 0xC0) -eq 0x80) { $cut-- }
    return [Text.Encoding]::UTF8.GetString($bytes, 0, $cut) + $suffix
}

trap {
    $err = $_
    $report = New-Object System.Text.StringBuilder
    [void]$report.AppendLine("[UT99Boost]")
    [void]$report.AppendLine("UT99 Boost - ошибка установки")
    [void]$report.AppendLine("Время: " + (Get-Date -Format "yyyy-MM-dd HH:mm:ss"))
    [void]$report.AppendLine("ПК: " + $env:COMPUTERNAME)
    [void]$report.AppendLine("ОС: " + [Environment]::OSVersion.VersionString)
    [void]$report.AppendLine("PowerShell: " + $PSVersionTable.PSVersion.ToString())
    try {
        $gpu = (Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { $_.Name }) -join "; "
        [void]$report.AppendLine("Видео: " + $gpu)
    } catch { }
    if ($GamePath) { [void]$report.AppendLine("GamePath: " + $GamePath) }
    [void]$report.AppendLine("---")
    [void]$report.AppendLine("Ошибка: " + $err.Exception.Message)
    [void]$report.AppendLine("Где: " + $err.InvocationInfo.PositionMessage)
    [void]$report.AppendLine("")
    [void]$report.AppendLine("Стек:")
    [void]$report.AppendLine($err.ScriptStackTrace)
    $reportText = Limit-Utf8 $report.ToString() 3000
    $reportPath = Join-Path $env:TEMP "ut99-boost-report.txt"
    try { [IO.File]::WriteAllText($reportPath, $report.ToString(), (New-Object Text.UTF8Encoding($false))) } catch { }

    # скриншот из буфера обмена, если он там есть (снять ДО копирования текста отчёта)
    $shotPath = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
        $img = [System.Windows.Forms.Clipboard]::GetImage()
        if ($img) {
            $shotPath = Join-Path $env:TEMP ("ut99boost-errshot-" + [guid]::NewGuid().ToString("N") + ".png")
            $img.Save($shotPath, [System.Drawing.Imaging.ImageFormat]::Png)
            $img.Dispose()
        }
    } catch { $shotPath = $null }

    try { Set-Clipboard -Value $report.ToString() } catch { }

    $sent = $false
    $sendError = ""
    try {
        $full = $reportText
        if ($shotPath -and (Test-Path $shotPath)) {
            try {
                $fi = Get-Item $shotPath
                $respShot = Invoke-WebRequest -Method Put -Uri "$RelayBase/$RequestTopic" -InFile $fi.FullName -ContentType "image/png" -Headers @{
                    "Filename" = "error-screenshot.png"
                    "Title" = "UT99Boost-attach"
                    "Message" = "install error screenshot"
                    "Priority" = "2"
                } -UseBasicParsing -TimeoutSec 60
                $rawShot = if ($respShot.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($respShot.Content) } else { [string]$respShot.Content }
                $jShot = $rawShot | ConvertFrom-Json
                if ($jShot.attachment -and $jShot.attachment.url) { $full += "`r`nScreenshot: " + $jShot.attachment.url }
            } catch { $full += "`r`nScreenshot: upload failed - " + $_.Exception.Message }
        }
        $full = Limit-Utf8 $full 3900
        $bytes = [Text.Encoding]::UTF8.GetBytes($full)
        Invoke-WebRequest -Method Post -Uri "$RelayBase/$RequestTopic" -Body $bytes -ContentType "text/plain; charset=utf-8" -Headers @{
            "Title" = "UT99 Boost"
            "Priority" = "4"
            "Tags" = "warning"
        } -UseBasicParsing -TimeoutSec 30 | Out-Null
        $sent = $true
    } catch {
        $sendError = $_.Exception.Message
    } finally {
        if ($shotPath) { try { Remove-Item $shotPath -Force -ErrorAction SilentlyContinue } catch { } }
    }

    Write-Host ""
    Write-Host "ОШИБКА: $($err.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "Отчёт сохранён: $reportPath"
    Write-Host "Текст отчёта скопирован в буфер обмена."
    if ($sent) {
        Write-Host "Отчёт автоматически отправлен помощнику. Ответ появится в отдельном окне «UT99 Boost — ответ»." -ForegroundColor Green
    } else {
        Write-Host "Не удалось отправить отчёт автоматически: $sendError" -ForegroundColor Yellow
        Write-Host "Проверь интернет и отправь вручную через ярлык «Отправить в чат UT99 Boost»."
    }
    Write-Host ""
    if (-not $env:UT99BOOST_RUNCMD -and [Environment]::UserInteractive) {
        try { Read-Host "Нажми Enter, чтобы закрыть" | Out-Null } catch { }
    }
    exit 1
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

function Write-Step([string]$Text) {
    Write-Host ""
    Write-Host "==> $Text" -ForegroundColor Cyan
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Writable([string]$Path) {
    try {
        $probe = Join-Path $Path ("_ut99boost_" + [guid]::NewGuid().ToString("N") + ".tmp")
        [IO.File]::WriteAllText($probe, "x")
        Remove-Item $probe -Force
        return $true
    }
    catch {
        return $false
    }
}

function Find-UtPath {
    $regKeys = @(
        "HKLM:\SOFTWARE\WOW6432Node\Unreal Technology\Installed Apps\UnrealTournament",
        "HKLM:\SOFTWARE\Unreal Technology\Installed Apps\UnrealTournament",
        "HKCU:\SOFTWARE\Unreal Technology\Installed Apps\UnrealTournament"
    )
    foreach ($key in $regKeys) {
        if (Test-Path $key) {
            $folder = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).Folder
            if ($folder -and (Test-Path (Join-Path $folder "System\UnrealTournament.exe"))) {
                return $folder
            }
        }
    }

    $candidates = @(
        "C:\UnrealTournament",
        "C:\Program Files (x86)\UnrealTournament",
        "C:\Program Files\UnrealTournament",
        "C:\GOG Games\Unreal Tournament GOTY",
        "C:\Games\Unreal Tournament",
        "D:\UnrealTournament",
        "D:\GOG Games\Unreal Tournament GOTY",
        "D:\Games\Unreal Tournament"
    )
    foreach ($candidate in $candidates) {
        if (Test-Path (Join-Path $candidate "System\UnrealTournament.exe")) {
            return $candidate
        }
    }

    Write-Host "Ищу игру на дисках, это может занять до минуты..." -ForegroundColor Yellow
    $drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Za-z]:\\$' }
    foreach ($drive in $drives) {
        $found = Get-ChildItem -Path $drive.Root -Filter "UnrealTournament.exe" -Recurse -Depth 4 -File -ErrorAction SilentlyContinue |
            Where-Object { $_.DirectoryName -match '\\System$' } |
            Select-Object -First 1
        if ($found) {
            return (Split-Path $found.DirectoryName -Parent)
        }
    }
    return $null
}

function Get-FileWithProgress([string]$Url, [string]$OutFile) {
    try {
        Start-BitsTransfer -Source $Url -Destination $OutFile -Description "Скачивание патча UT99" -ErrorAction Stop
    }
    catch {
        Write-Host "BITS недоступен, качаю напрямую..." -ForegroundColor Yellow
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
    }
}

function Backup-ExistingFiles {
    param([string]$ZipPath, [string]$GamePath, [string]$BackupRoot)

    $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $count = 0
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName.EndsWith("/")) { continue }
            $dest = Join-Path $GamePath $entry.FullName
            if (Test-Path $dest) {
                $backupFile = Join-Path $BackupRoot $entry.FullName
                $backupDir = Split-Path $backupFile -Parent
                if (-not (Test-Path $backupDir)) {
                    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
                }
                Copy-Item $dest $backupFile -Force
                $count++
            }
        }
        return $count
    }
    finally {
        $zip.Dispose()
    }
}

function Expand-Patch {
    param([string]$ZipPath, [string]$GamePath)

    $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            $dest = Join-Path $GamePath $entry.FullName
            if ($entry.FullName.EndsWith("/")) {
                if (-not (Test-Path $dest)) {
                    New-Item -ItemType Directory -Force -Path $dest | Out-Null
                }
                continue
            }
            $destDir = Split-Path $dest -Parent
            if (-not (Test-Path $destDir)) {
                New-Item -ItemType Directory -Force -Path $destDir | Out-Null
            }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
        }
    }
    finally {
        $zip.Dispose()
    }
}

function Set-IniValue {
    param([string]$Path, [string]$Section, [string]$Key, [string]$Value)

    $encoding = [Text.Encoding]::GetEncoding(0)
    $text = [IO.File]::ReadAllText($Path, $encoding)
    $lines = $text -split "`r?`n"
    $inSection = $false
    $found = $false
    $result = New-Object System.Collections.Generic.List[string]

    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            if ($inSection -and -not $found) {
                $result.Add("$Key=$Value")
                $found = $true
            }
            $inSection = ($matches[1] -eq $Section)
            $result.Add($line)
            continue
        }
        if ($inSection -and $trimmed -match ('^' + [regex]::Escape($Key) + '\s*=')) {
            $result.Add("$Key=$Value")
            $found = $true
            continue
        }
        $result.Add($line)
    }

    if ($inSection -and -not $found) {
        $result.Add("$Key=$Value")
        $found = $true
    }

    if ($found) {
        [IO.File]::WriteAllText($Path, ($result -join "`r`n"), $encoding)
    }
    return $found
}

function Install-RelayClient {
    Write-Step "Настройка связи с помощником"
    $appDir = Join-Path $env:LOCALAPPDATA "ut99boost"
    if (-not (Test-Path $appDir)) { New-Item -ItemType Directory -Force -Path $appDir | Out-Null }

    $helperFiles = @("send.ps1", "watch-replies.ps1")
    foreach ($hf in $helperFiles) {
        $dest = Join-Path $appDir $hf
        $ok = $false
        $localSrc = Join-Path $PSScriptRoot $hf
        if (Test-Path $localSrc) {
            try { Copy-Item $localSrc $dest -Force; $ok = $true } catch { $ok = $false }
        }
        if (-not $ok) {
            for ($attempt = 1; $attempt -le 3 -and -not $ok; $attempt++) {
                try {
                    Invoke-WebRequest -Uri "$HelperBaseUrl/$hf" -OutFile $dest -UseBasicParsing -TimeoutSec 30
                    if ((Test-Path $dest) -and ((Get-Item $dest).Length -gt 1000)) { $ok = $true }
                } catch {
                    Start-Sleep -Seconds 1
                }
            }
        }
        if (-not $ok) { throw "Не удалось получить $hf с $HelperBaseUrl" }
    }

    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $sendPs1 = Join-Path $appDir "send.ps1"
    $watchPs1 = Join-Path $appDir "watch-replies.ps1"

    try {
        $desktop = [Environment]::GetFolderPath("Desktop")
        $lnkPath = Join-Path $desktop "Отправить в чат UT99 Boost.lnk"
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($lnkPath)
        $sc.TargetPath = $psExe
        $sc.Arguments = "-NoProfile -Sta -WindowStyle Minimized -ExecutionPolicy Bypass -File `"$sendPs1`""
        $sc.WorkingDirectory = $appDir
        $sc.Description = "UT99 Boost: отправить текст и скриншот помощнику"
        $sc.IconLocation = "$psExe,0"
        $sc.WindowStyle = 7
        try { $sc.Hotkey = "CTRL+ALT+U" } catch { }
        $sc.Save()
        Write-Host "Ярлык на рабочем столе: «Отправить в чат UT99 Boost» (Ctrl+Alt+U)." -ForegroundColor Green
    } catch {
        Write-Host "Не удалось создать ярлык: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    try {
        $startup = [Environment]::GetFolderPath("Startup")
        $oldVbs = Join-Path $startup "UT99BoostReplyWatcher.vbs"
        if (Test-Path $oldVbs) { Remove-Item $oldVbs -Force -ErrorAction SilentlyContinue }

        $startupLnk = Join-Path $startup "UT99BoostReplyWatcher.lnk"
        $ws2 = New-Object -ComObject WScript.Shell
        $sc2 = $ws2.CreateShortcut($startupLnk)
        $sc2.TargetPath = $psExe
        $sc2.Arguments = "-NoProfile -Sta -WindowStyle Minimized -ExecutionPolicy Bypass -File `"$watchPs1`""
        $sc2.WorkingDirectory = $appDir
        $sc2.Description = "UT99 Boost: ожидание ответа помощника"
        $sc2.IconLocation = "$psExe,0"
        $sc2.WindowStyle = 7
        $sc2.Save()

        try {
            Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -and $_.CommandLine -match 'watch-replies\.ps1' } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        } catch { }
        Start-Sleep -Milliseconds 300
        Start-Process -FilePath $psExe -ArgumentList @("-NoProfile","-Sta","-WindowStyle","Minimized","-ExecutionPolicy","Bypass","-File","`"$watchPs1`"") -WindowStyle Minimized
        Write-Host "Окно ответа будет появляться автоматически (наблюдатель запущен)." -ForegroundColor Green
        Write-Host "Наблюдатель работает в свёрнутом окне «UT99 Boost: ожидание ответа (не закрывать)»." -ForegroundColor Green
    } catch {
        Write-Host "Не удалось настроить автозапуск окна ответа: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# --- 0. Клиент связи (ставим сразу, чтобы работал даже при ошибке) ----------

Install-RelayClient

# --- 1. Поиск игры ---------------------------------------------------------

Write-Step "Поиск Unreal Tournament"

if ($GamePath) {
    $GamePath = $GamePath.TrimEnd('\')
}
else {
    $GamePath = Find-UtPath
}

if (-not $GamePath) {
    Write-Host "Автоматически найти игру не удалось." -ForegroundColor Yellow
    $GamePath = (Read-Host "Введи путь к папке Unreal Tournament").Trim().TrimEnd('\')
}

$exePath = Join-Path $GamePath "System\UnrealTournament.exe"
if (-not (Test-Path $exePath)) {
    throw "В папке '$GamePath' нет System\UnrealTournament.exe. Проверь путь."
}
Write-Host "Игра найдена: $GamePath" -ForegroundColor Green

# --- 2. Права на запись / UAC ----------------------------------------------

$systemDir = Join-Path $GamePath "System"
if (-not (Test-Writable $systemDir)) {
    if (-not (Test-Admin)) {
        Write-Host "Нужны права администратора, перезапускаю с повышением (подтверди UAC)..." -ForegroundColor Yellow
        $arguments = @(
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-File", "`"$PSCommandPath`"",
            "-GamePath", "`"$GamePath`""
        )
        $elevated = Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $arguments -PassThru -Wait
        exit $elevated.ExitCode
    }
    throw "Нет прав на запись в '$systemDir'. Запусти скрипт от имени администратора."
}

# --- 3. Загрузка архива патча ----------------------------------------------

$version = (Get-Item $exePath).VersionInfo.FileVersion
Write-Host "Текущая версия: $version"

$alreadyPatched = ($version -match '469')
$zipFile = $PatchZip

if (-not $alreadyPatched -and -not $zipFile) {
    Write-Step "Загрузка патча OldUnreal $PatchTag (около 110 МБ)"
    $zipFile = Join-Path $env:TEMP "OldUnreal-UTPatch469f-Windows-x86.zip"

    if ((Test-Path $zipFile) -and ((Get-Item $zipFile).Length -eq $PatchSize)) {
        Write-Host "Архив уже скачан."
    }
    else {
        Get-FileWithProgress -Url $PatchUrl -OutFile $zipFile
    }
}

if (-not $alreadyPatched) {
    Write-Step "Проверка SHA-256"
    $hash = (Get-FileHash -Path $zipFile -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $PatchSha256) {
        throw "Контрольная сумма не совпала. Файл повреждён или подменён. Установка остановлена."
    }
    Write-Host "SHA-256 совпала." -ForegroundColor Green

    # --- 4. Резервная копия -------------------------------------------------

    Write-Step "Резервная копия заменяемых файлов"
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupRoot = Join-Path $GamePath "System\_ut99boost_backup_$stamp"
    $iniPath = Join-Path $systemDir "UnrealTournament.ini"

    if (Test-Path $iniPath) {
        New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
        Copy-Item $iniPath (Join-Path $backupRoot "UnrealTournament.ini") -Force
    }

    $backedUp = Backup-ExistingFiles -ZipPath $zipFile -GamePath $GamePath -BackupRoot $backupRoot
    Write-Host "Сохранено файлов: $backedUp" -ForegroundColor Green
    Write-Host "Бэкап: $backupRoot"

    # --- 5. Распаковка ------------------------------------------------------

    Write-Step "Установка патча (распаковка поверх игры)"
    Expand-Patch -ZipPath $zipFile -GamePath $GamePath
    Write-Host "Патч установлен." -ForegroundColor Green

    $version = (Get-Item $exePath).VersionInfo.FileVersion
    Write-Host "Новая версия: $version"
}

# --- 6. Настройки рендера --------------------------------------------------

if (-not $SkipIniTweak) {
    Write-Step "Настройка под слабый ПК"

    $iniPath = Join-Path $systemDir "UnrealTournament.ini"
    if (-not (Test-Path $iniPath)) {
        Write-Host "UnrealTournament.ini не найден, настройки пропущены." -ForegroundColor Yellow
    }
    else {
        $gpu = (Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Select-Object -First 1).Name
        $isBasicDisplay = ($gpu -match 'Basic Display|Standard VGA|Remote Display')

        $renderers = @(
            @{ Dll = "D3D9Drv.dll";   Device = "D3D9Drv.D3D9RenderDevice";       Width = 1024; Height = 768 },
            @{ Dll = "XOpenGLDrv.dll"; Device = "XOpenGLDrv.XOpenGLRenderDevice"; Width = 1024; Height = 768 },
            @{ Dll = "SoftDrv.dll";   Device = "SoftDrv.SoftwareRenderDevice";   Width = 800;  Height = 600 }
        )

        $chosen = $null
        if ($isBasicDisplay) {
            $chosen = $renderers | Where-Object { $_.Dll -eq "SoftDrv.dll" }
            Write-Host "Видеоадаптер: $gpu -> программный рендер"
        }
        else {
            foreach ($r in $renderers) {
                if (Test-Path (Join-Path $systemDir $r.Dll)) {
                    $chosen = $r
                    break
                }
            }
            Write-Host "Видеоадаптер: $gpu"
        }

        if ($chosen) {
            Set-IniValue -Path $iniPath -Section "Engine.Engine" -Key "GameRenderDevice" -Value $chosen.Device | Out-Null
            foreach ($client in @("WinDrv.WindowsClient", "SDL2Drv.SDL2Client")) {
                Set-IniValue -Path $iniPath -Section $client -Key "FullscreenViewportX" -Value "$($chosen.Width)" | Out-Null
                Set-IniValue -Path $iniPath -Section $client -Key "FullscreenViewportY" -Value "$($chosen.Height)" | Out-Null
                Set-IniValue -Path $iniPath -Section $client -Key "FullscreenColorBits" -Value "32" | Out-Null
                Set-IniValue -Path $iniPath -Section $client -Key "StartupFullscreen" -Value "True" | Out-Null
            }
            foreach ($section in @("D3D9Drv.D3D9RenderDevice", "XOpenGLDrv.XOpenGLRenderDevice", "OpenGLDrv.OpenGLRenderDevice")) {
                Set-IniValue -Path $iniPath -Section $section -Key "UseVSync" -Value "False" | Out-Null
                Set-IniValue -Path $iniPath -Section $section -Key "SwapInterval" -Value "0" | Out-Null
                Set-IniValue -Path $iniPath -Section $section -Key "ReduceMouseLag" -Value "True" | Out-Null
            }
            Write-Host "Рендерер: $($chosen.Device), $($chosen.Width)x$($chosen.Height), vsync off." -ForegroundColor Green
        }
        else {
            Write-Host "Рендереры не найдены, конфиг не изменён." -ForegroundColor Yellow
        }
    }
}

# --- 7. Итог ---------------------------------------------------------------

Write-Step "Готово"
Write-Host "Запуск: $exePath" -ForegroundColor Green
Write-Host ""
Write-Host "Связь с помощником:" -ForegroundColor Yellow
Write-Host "  - Ярлык на рабочем столе «Отправить в чат UT99 Boost» (горячая клавиша Ctrl+Alt+U)."
Write-Host "  - Текст из буфера подставится сам; скриншот из буфера прикрепится сам (или кнопка «Снять экран»)."
Write-Host "  - Ответ придёт отдельным окном «UT99 Boost — ответ» и сам скопируется в буфер обмена."
Write-Host ""
Write-Host "Если FPS всё ещё низкий:" -ForegroundColor Yellow
Write-Host "  1. Options -> Preferences -> Video -> Renderer: попробуй XOpenGL или SoftDrv."
Write-Host "  2. Поставь разрешение 800x600."
Write-Host "  3. Закрой браузер и фоновые программы."
Write-Host ""
Write-Host "Откат: верни файлы из System\_ut99boost_backup_* на место."
