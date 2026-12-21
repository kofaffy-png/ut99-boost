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

trap {
    $err = $_
    $report = New-Object System.Text.StringBuilder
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
    $reportPath = Join-Path $env:TEMP "ut99-boost-report.txt"
    try { [IO.File]::WriteAllText($reportPath, $report.ToString(), (New-Object Text.UTF8Encoding($false))) } catch { }

    Write-Host ""
    Write-Host "ОШИБКА: $($err.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "Отчёт сохранён: $reportPath"
    Write-Host "Если установить не получается — покажи этот файл или пришли его скриншот."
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
            if ($folder) {
                $folder = ([string]$folder).Trim().Trim('"').TrimEnd('\')
                if (Test-Path (Join-Path $folder "System\UnrealTournament.exe")) {
                    return $folder
                }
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

# --- 1. Поиск игры ---------------------------------------------------------

Write-Step "Поиск Unreal Tournament"

if ($GamePath) {
    $GamePath = ([string]$GamePath).Trim().Trim('"').TrimEnd('\')
}
else {
    $GamePath = Find-UtPath
}
if ($GamePath) {
    $GamePath = ([string]$GamePath).Trim().Trim('"').TrimEnd('\')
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
Write-Host "Если FPS всё ещё низкий:" -ForegroundColor Yellow
Write-Host "  1. Options -> Preferences -> Video -> Renderer: попробуй XOpenGL или SoftDrv."
Write-Host "  2. Поставь разрешение 800x600."
Write-Host "  3. Закрой браузер и фоновые программы."
Write-Host ""
Write-Host "Откат: верни файлы из System\_ut99boost_backup_* на место."
