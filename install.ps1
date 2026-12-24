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
      8. Выдаёт обычному пользователю права на запись в папку игры
         (нужно мастеру первого запуска и сохранению настроек).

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
$script:CurrentStep = "Запуск"
$backupRoot  = $null

trap {
    $err = $_
    $report = New-Object System.Text.StringBuilder
    [void]$report.AppendLine("UT99 Boost - ошибка установки")
    [void]$report.AppendLine("Время: " + (Get-Date -Format "yyyy-MM-dd HH:mm:ss"))
    [void]$report.AppendLine("ПК: " + $env:COMPUTERNAME)
    [void]$report.AppendLine("ОС: " + [Environment]::OSVersion.VersionString)
    [void]$report.AppendLine("PowerShell: " + $PSVersionTable.PSVersion.ToString())
    if ($script:CurrentStep) { [void]$report.AppendLine("Шаг: " + $script:CurrentStep) }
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
    $script:CurrentStep = $Text
    Write-Host ""
    Write-Host "==> $Text" -ForegroundColor Cyan
}

function Test-UtPatched([string]$GamePath) {
    $sysDir = Join-Path $GamePath "System"
    $exe = Join-Path $sysDir "UnrealTournament.exe"
    if (-not (Test-Path $exe)) { return $false }
    # У exe UT99 нет ресурса версии (FileVersion пустой и до, и после патча),
    # поэтому определяем 469 по файлам, которые появляются только с патчем.
    foreach ($marker in @("D3D9Drv.dll", "D3D11Drv.dll", "XOpenGLDrv.dll")) {
        if (-not (Test-Path (Join-Path $sysDir $marker))) { return $false }
    }
    return ((Get-Item $exe).Length -gt 500000)
}

function Test-RussianLegacyLocalization([string]$GamePath) {
    # Старые русские сборки (R.G. Virtus и подобные) держат перевод в System\*.int
    # в cp1251. Патч 469f кладёт локализации в SystemLocalized\* и при Language=int
    # показывает английское меню. Ищем русские слова в старых файлах перевода.
    foreach ($name in @("Engine.int", "Botpack.int")) {
        $file = Join-Path $GamePath "System\$name"
        if (-not (Test-Path $file)) { continue }
        try {
            $bytes = [IO.File]::ReadAllBytes($file)
        }
        catch { continue }
        if (@($bytes | Where-Object { $_ -ge 128 }).Count -eq 0) { continue }
        $text = [Text.Encoding]::GetEncoding(1251).GetString($bytes)
        if ([regex]::IsMatch($text, '[А-Яа-яЁё]{3,}')) { return $true }
    }
    return $false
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

function Grant-GameWriteAccess([string]$GamePath) {
    # Игра и мастер первого запуска пишут конфиг, логи и тестовый Detected.log
    # прямо в папку игры. В Program Files у обычного пользователя там только чтение:
    # без этого мастер 75 секунд ждёт файл и Windows пишет "Не отвечает".
    $icacls = Join-Path $env:SystemRoot "System32\icacls.exe"
    if (-not (Test-Path $icacls)) { return $false }
    & $icacls $GamePath /grant "*S-1-5-32-545:(OI)(CI)M" /T /C /Q | Out-Null
    return ($LASTEXITCODE -eq 0)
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
        "C:\Program Files (x86)\R.G. Virtus\Unreal",
        "C:\Program Files\R.G. Virtus\Unreal",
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
    $done = $false
    try {
        Start-BitsTransfer -Source $Url -Destination $OutFile -Description "Скачивание патча UT99" -ErrorAction Stop
        if ((Test-Path $OutFile) -and ((Get-Item $OutFile).Length -gt 0)) { $done = $true }
    }
    catch {
        Write-Host "BITS недоступен ($($_.Exception.Message)), качаю напрямую..." -ForegroundColor Yellow
    }
    if (-not $done) {
        $oldProgress = $ProgressPreference
        $ProgressPreference = "SilentlyContinue"
        try {
            Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -TimeoutSec 600
        }
        finally {
            $ProgressPreference = $oldProgress
        }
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

function Read-IniDocument {
    param([string]$Path, [switch]$Legacy)

    $bytes = [IO.File]::ReadAllBytes($Path)
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    $encoding = $null
    $preamble = 0

    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $preamble = 3
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = New-Object System.Text.UnicodeEncoding($false, $true)
        $preamble = 2
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = New-Object System.Text.UnicodeEncoding($true, $true)
        $preamble = 2
    }
    else {
        if ($Legacy) {
            # Старые 436-конфиги на русской Windows записаны в cp1251.
            $encoding = [Text.Encoding]::GetEncoding(1251)
        }
        else {
            $isUtf8 = $false
            try {
                [void]$utf8Strict.GetString($bytes)
                $isUtf8 = $true
            }
            catch { }
            if ($isUtf8) { $encoding = New-Object System.Text.UTF8Encoding($false) }
            else {
                # Старые 436-конфиги хранят кириллицу в cp1251; при чтении/записи
                # через cp1251 байты сохраняются даже на нерусской Windows.
                $encoding = [Text.Encoding]::GetEncoding(1251)
            }
        }
    }

    $text = $encoding.GetString($bytes, $preamble, $bytes.Length - $preamble)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }

    $newLine = "`r`n"
    if ($text.Length -gt 0 -and -not $text.Contains("`r`n")) { $newLine = "`n" }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in ($text -split "`r?`n")) { $lines.Add($line) }

    return [pscustomobject]@{
        Lines    = $lines
        Encoding = $encoding
        NewLine  = $newLine
    }
}

function New-EmptyIniDocument {
    # 469 пишет свои ini в UTF-8 с BOM — сохраняем тот же формат для новых файлов.
    return [pscustomobject]@{
        Lines    = (New-Object 'System.Collections.Generic.List[string]')
        Encoding = (New-Object System.Text.UTF8Encoding($true))
        NewLine  = "`r`n"
    }
}

function Save-IniDocument {
    param([string]$Path, $Document)

    $text = [string]::Join($Document.NewLine, $Document.Lines)
    $encoding = $Document.Encoding
    # Если в UTF-8-файл без BOM попадает кириллица из старого профиля,
    # добавляем BOM — так 469 гарантированно читает файл как UTF-8.
    if ($encoding -is [System.Text.UTF8Encoding] -and $encoding.GetPreamble().Length -eq 0 -and [regex]::IsMatch($text, '[^\x00-\x7F]')) {
        $encoding = New-Object System.Text.UTF8Encoding($true)
    }
    [IO.File]::WriteAllText($Path, $text, $encoding)
}

function Get-IniValueFromDoc {
    param($Document, [string]$Section, [string]$Key)

    $inSection = $false
    $keyPattern = '^\s*' + [regex]::Escape($Key) + '\s*=(.*)$'
    foreach ($line in $Document.Lines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $inSection = ($matches[1] -eq $Section)
            continue
        }
        if ($inSection -and $line -match $keyPattern) {
            return $matches[1].Trim()
        }
    }
    return $null
}

function Set-IniValueInDoc {
    param($Document, [string]$Section, [string]$Key, [string]$Value)

    $lines = $Document.Lines
    $target = "$Key=$Value"
    $keyPattern = '^\s*' + [regex]::Escape($Key) + '\s*='
    $inSection = $false
    $sectionFound = $false
    $found = $false
    $changed = $false
    $i = 0

    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $isTargetSection = ($matches[1] -eq $Section)
            if ($inSection -and -not $found) {
                $lines.Insert($i, $target)
                $i++
                $found = $true
                $changed = $true
            }
            $inSection = $isTargetSection
            if ($inSection) { $sectionFound = $true }
            $i++
            continue
        }
        if ($inSection -and ($line -match $keyPattern)) {
            $found = $true
            if ($line -cne $target) {
                $lines[$i] = $target
                $changed = $true
            }
        }
        $i++
    }

    if ($inSection -and -not $found) {
        $lines.Add($target)
        $found = $true
        $changed = $true
    }

    if (-not $sectionFound) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne "") { $lines.Add("") }
        $lines.Add("[$Section]")
        $lines.Add($target)
        $changed = $true
    }

    return $changed
}

function Set-IniValue {
    param([string]$Path, [string]$Section, [string]$Key, [string]$Value)

    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $document = Read-IniDocument -Path $Path
    $changed = Set-IniValueInDoc -Document $document -Section $Section -Key $Key -Value $Value
    if ($changed) {
        Save-IniDocument -Path $Path -Document $document
    }
    return $changed
}

function Get-VirtualStoreRoot {
    param([string]$GamePath)

    $normalized = ([string]$GamePath).TrimEnd('\')
    if ($normalized -notmatch '^([A-Za-z]):\\(.+)$') { return $null }
    $root = Join-Path $env:LOCALAPPDATA ("VirtualStore\" + $matches[2])
    if (Test-Path -LiteralPath $root) { return $root }
    return $null
}

function Test-LegacyIni {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try { $document = Read-IniDocument -Path $Path -Legacy }
    catch { return $false }

    # 469-конфиг всегда содержит новые ключи; старый 436 — только GUIScale и никаких Raw Input/AutoGUIScale.
    if ($null -ne (Get-IniValueFromDoc $document "UMenu.UMenuRootWindow" "AutoGUIScale")) { return $false }
    if ($null -ne (Get-IniValueFromDoc $document "UMenu.UMenuRootWindow" "ConfiguredGUIScale")) { return $false }
    if ($null -ne (Get-IniValueFromDoc $document "WinDrv.WindowsClient" "UseRawHIDInput")) { return $false }
    if ((Get-IniValueFromDoc $document "FirstRun" "FirstRun") -eq "469") { return $false }

    return (($null -ne (Get-IniValueFromDoc $document "WinDrv.WindowsClient" "FullscreenViewportX")) -or
            ($null -ne (Get-IniValueFromDoc $document "Engine.Engine" "GameRenderDevice")))
}

function Find-LegacyIni {
    param([string]$SystemDir, [string]$VirtualStoreRoot)

    $candidates = New-Object 'System.Collections.Generic.List[string]'
    if ($VirtualStoreRoot) {
        $vsIni = Join-Path $VirtualStoreRoot "System\UnrealTournament.ini"
        if (Test-Path -LiteralPath $vsIni) { $candidates.Add($vsIni) }
    }
    $realIni = Join-Path $SystemDir "UnrealTournament.ini"
    if (Test-Path -LiteralPath $realIni) { $candidates.Add($realIni) }

    $backupDirs = Get-ChildItem -LiteralPath $SystemDir -Directory -Filter "_ut99boost_*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTimeUtc -Descending
    foreach ($dir in $backupDirs) {
        foreach ($name in @("UnrealTournament.ini", "UnrealTournament.ini.before-repair")) {
            $file = Join-Path $dir.FullName $name
            if (Test-Path -LiteralPath $file) { $candidates.Add($file) }
        }
    }

    $ordered = $candidates | Sort-Object { (Get-Item -LiteralPath $_).LastWriteTimeUtc } -Descending
    foreach ($candidate in $ordered) {
        if (Test-LegacyIni $candidate) { return $candidate }
    }
    return $null
}

function Get-OldSaveDirs {
    param([string]$LegacyIniPath, [string]$VirtualStoreRoot)

    $dirs = New-Object 'System.Collections.Generic.List[string]'
    if ($VirtualStoreRoot) {
        $vsSave = Join-Path $VirtualStoreRoot "Save"
        if (Test-Path -LiteralPath $vsSave -PathType Container) { $dirs.Add($vsSave) }
    }
    if ($LegacyIniPath) {
        try {
            $document = Read-IniDocument -Path $LegacyIniPath -Legacy
            $savePath = Get-IniValueFromDoc $document "Core.System" "SavePath"
            if ($savePath) {
                $savePath = $savePath.Trim().Trim('"')
                # ../Save — штатный путь, он уже указывает на реальную папку Save рядом с System.
                if ($savePath -notmatch '^\.\.[\\/]Save[\\/]?$') {
                    if (-not [IO.Path]::IsPathRooted($savePath)) {
                        $savePath = [IO.Path]::GetFullPath((Join-Path (Split-Path $LegacyIniPath -Parent) $savePath))
                    }
                    if (Test-Path -LiteralPath $savePath -PathType Container) { $dirs.Add($savePath) }
                }
            }
        }
        catch { }
    }
    return @($dirs | Select-Object -Unique)
}

function Copy-MissingLegacySaves {
    param([string]$GamePath, [string[]]$OldSaveDirs)

    $dest = [IO.Path]::GetFullPath((Join-Path $GamePath "Save"))
    $copied = 0
    $existing = 0
    if (Test-Path -LiteralPath $dest -PathType Container) {
        $existing = @(Get-ChildItem -LiteralPath $dest -File -Filter "*.usa" -ErrorAction SilentlyContinue).Count
    }
    foreach ($dir in @($OldSaveDirs)) {
        if (-not $dir -or -not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        $srcFull = [IO.Path]::GetFullPath($dir).TrimEnd('\')
        if ($srcFull -ieq $dest.TrimEnd('\')) { continue }

        $files = Get-ChildItem -LiteralPath $dir -File -Filter "*.usa" -ErrorAction SilentlyContinue
        foreach ($file in @($files)) {
            $target = Join-Path $dest $file.Name
            if (Test-Path -LiteralPath $target) {
                continue
            }
            if (-not (Test-Path -LiteralPath $dest)) {
                New-Item -ItemType Directory -Force -Path $dest | Out-Null
            }
            [IO.File]::Copy($file.FullName, $target, $false)
            try { [IO.File]::SetLastWriteTimeUtc($target, $file.LastWriteTimeUtc) } catch { }
            $copied++
        }
    }
    return [pscustomobject]@{ Copied = $copied; Existing = $existing }
}

function Merge-LegacyUserIni {
    param([string]$SystemDir, [string]$VirtualStoreRoot)

    $result = [pscustomobject]@{
        Found         = $false
        Changed       = $false
        FullRestore   = $false
        SlotsRestored = 0
        OldSlotCount  = 0
    }
    if (-not $VirtualStoreRoot) { return $result }
    $legacyPath = Join-Path $VirtualStoreRoot "System\User.ini"
    if (-not (Test-Path -LiteralPath $legacyPath)) { return $result }
    $result.Found = $true

    $old = Read-IniDocument -Path $legacyPath -Legacy
    $userPath = Join-Path $SystemDir "User.ini"
    $currentExists = Test-Path -LiteralPath $userPath
    if ($currentExists) {
        $current = Read-IniDocument -Path $userPath
    }
    else {
        $current = New-EmptyIniDocument
    }

    $oldSlotCount = 0
    $currentHasSaves = $false
    foreach ($i in 0..4) {
        $oldSlot = Get-IniValueFromDoc $old "UTMenu.SlotWindow" "Saves[$i]"
        if ($oldSlot -and $oldSlot.Trim() -ne "") { $oldSlotCount++ }
        if ($currentExists) {
            $curSlot = Get-IniValueFromDoc $current "UTMenu.SlotWindow" "Saves[$i]"
            if ($curSlot -and $curSlot.Trim() -ne "") { $currentHasSaves = $true }
        }
    }
    $result.OldSlotCount = $oldSlotCount
    $fullRestore = (-not $currentExists) -or ($oldSlotCount -gt 0 -and -not $currentHasSaves)
    $result.FullRestore = $fullRestore

    $changed = $false
    $section = $null
    foreach ($line in $old.Lines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $section = $matches[1]
            continue
        }
        if ($null -eq $section -or $trimmed -eq "" -or $trimmed.StartsWith(";")) { continue }
        if ($line -notmatch '^\s*([^;=][^=]*?)\s*=(.*)$') { continue }

        $key = $matches[1].Trim()
        $value = $matches[2]
        if ($value -eq $null -or $value.Trim() -eq "") { continue }

        $isSaveSlot = ($section -eq "UTMenu.SlotWindow" -and $key -match '^Saves\[[0-4]\]$')
        if ($fullRestore -and -not $isSaveSlot) {
            if (Set-IniValueInDoc -Document $current -Section $section -Key $key -Value $value) { $changed = $true }
            continue
        }

        $curValue = Get-IniValueFromDoc $current $section $key
        if ($null -eq $curValue -or $curValue.Trim() -eq "") {
            if (Set-IniValueInDoc -Document $current -Section $section -Key $key -Value $value) {
                $changed = $true
                if ($isSaveSlot) { $result.SlotsRestored++ }
            }
        }
    }

    if ($changed) {
        Save-IniDocument -Path $userPath -Document $current
        $result.Changed = $true
    }
    return $result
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
    $GamePath = (Read-Host "Введи путь к папке Unreal Tournament").Trim().Trim('"').TrimEnd('\')
}

$exePath = Join-Path $GamePath "System\UnrealTournament.exe"
if (-not (Test-Path $exePath)) {
    throw "В папке '$GamePath' нет System\UnrealTournament.exe. Проверь путь."
}
Write-Host "Игра найдена: $GamePath" -ForegroundColor Green

if (Get-Process -Name "UnrealTournament" -ErrorAction SilentlyContinue) {
    throw "Unreal Tournament уже запущен. Закрой игру и запусти установку снова."
}

# --- 2. Права на запись / UAC ----------------------------------------------

$systemDir = Join-Path $GamePath "System"
if (-not (Test-Writable $systemDir) -or -not (Test-Writable $GamePath)) {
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

$alreadyPatched = Test-UtPatched $GamePath
$legacyRussian = Test-RussianLegacyLocalization $GamePath
if ($alreadyPatched) {
    Write-Host "Патч OldUnreal 469 уже установлен — распаковка не нужна." -ForegroundColor Green
}
else {
    Write-Host "Патч OldUnreal не установлен (оригинальная версия игры)."
}
$zipFile = $PatchZip

if (-not $alreadyPatched -and -not $zipFile) {
    Write-Step "Загрузка патча OldUnreal $PatchTag (около 110 МБ)"
    $zipFile = Join-Path $env:TEMP "OldUnreal-UTPatch469f-Windows-x86.zip"

    $valid = $false
    if ((Test-Path $zipFile) -and ((Get-Item $zipFile).Length -eq $PatchSize)) {
        $valid = ((Get-FileHash -Path $zipFile -Algorithm SHA256).Hash.ToLower() -eq $PatchSha256)
        if ($valid) {
            Write-Host "Архив уже скачан." -ForegroundColor Green
        }
        else {
            Write-Host "Скачанный ранее архив повреждён, качаю заново..." -ForegroundColor Yellow
            Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not $valid) {
        $lastErr = ""
        for ($attempt = 1; $attempt -le 3 -and -not $valid; $attempt++) {
            try {
                if (Test-Path $zipFile) { Remove-Item $zipFile -Force -ErrorAction SilentlyContinue }
                Get-FileWithProgress -Url $PatchUrl -OutFile $zipFile
                if (Test-Path $zipFile) {
                    $valid = ((Get-FileHash -Path $zipFile -Algorithm SHA256).Hash.ToLower() -eq $PatchSha256)
                    if (-not $valid) { $lastErr = "контрольная сумма не совпала" }
                }
                else {
                    $lastErr = "файл не скачался"
                }
            }
            catch {
                $lastErr = $_.Exception.Message
            }
            if (-not $valid) {
                Remove-Item $zipFile -Force -ErrorAction SilentlyContinue
                if ($attempt -lt 3) {
                    Write-Host "Попытка $attempt не удалась ($lastErr), пробую ещё раз..." -ForegroundColor Yellow
                    Start-Sleep -Seconds 2
                }
            }
        }
        if (-not $valid) {
            throw "Не удалось скачать патч: $lastErr. Проверь интернет и попробуй снова."
        }
        Write-Host "Архив скачан." -ForegroundColor Green
    }
}

if (-not $alreadyPatched) {
    Write-Step "Проверка SHA-256"
    if (-not $zipFile -or -not (Test-Path $zipFile)) {
        throw "Архив патча не найден: $zipFile"
    }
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

    if (Test-Path -LiteralPath $iniPath) {
        New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
        Copy-Item -LiteralPath $iniPath (Join-Path $backupRoot "UnrealTournament.ini") -Force
    }
    $userIniPath = Join-Path $systemDir "User.ini"
    if (Test-Path -LiteralPath $userIniPath) {
        New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
        Copy-Item -LiteralPath $userIniPath (Join-Path $backupRoot "User.ini") -Force
    }

    $backedUp = Backup-ExistingFiles -ZipPath $zipFile -GamePath $GamePath -BackupRoot $backupRoot
    Write-Host "Сохранено файлов: $backedUp" -ForegroundColor Green
    Write-Host "Бэкап: $backupRoot"

    # --- 5. Распаковка ------------------------------------------------------

    Write-Step "Установка патча (распаковка поверх игры)"
    Expand-Patch -ZipPath $zipFile -GamePath $GamePath
    Write-Host "Патч 469f установлен." -ForegroundColor Green
}

# --- 6. Настройки рендера, восстановление старых настроек -------------------

if (-not $SkipIniTweak) {
    Write-Step "Настройка под слабый ПК и восстановление старых настроек"

    $iniPath = Join-Path $systemDir "UnrealTournament.ini"
    $userIniPath = Join-Path $systemDir "User.ini"
    $virtualStoreRoot = Get-VirtualStoreRoot $GamePath
    if ($virtualStoreRoot) {
        Write-Host "Найдены старые данные игры в VirtualStore: $virtualStoreRoot" -ForegroundColor Yellow
    }

    $legacyIniPath = Find-LegacyIni -SystemDir $systemDir -VirtualStoreRoot $virtualStoreRoot
    if ($legacyIniPath) {
        Write-Host "Старый конфиг до патча: $legacyIniPath" -ForegroundColor Yellow
    }

    # Если после патча реальный ini ещё не создан (игра запускалась только до патча),
    # а старый конфиг найден, берём за основу Default.ini от 469.
    $defaultIni = Join-Path $systemDir "Default.ini"
    if (-not (Test-Path -LiteralPath $iniPath) -and $legacyIniPath -and (Test-Path -LiteralPath $defaultIni)) {
        Copy-Item -LiteralPath $defaultIni -Destination $iniPath -Force
    }

    if (-not (Test-Path -LiteralPath $iniPath)) {
        Write-Host "UnrealTournament.ini не найден, настройки пропущены." -ForegroundColor Yellow
    }
    else {
        $iniOriginalBytes = [IO.File]::ReadAllBytes($iniPath)
        $userOriginalBytes = $null
        if (Test-Path -LiteralPath $userIniPath) {
            $userOriginalBytes = [IO.File]::ReadAllBytes($userIniPath)
        }

        if (Test-LegacyIni $iniPath) {
            $iniDoc = Read-IniDocument -Path $iniPath -Legacy
        }
        else {
            $iniDoc = Read-IniDocument -Path $iniPath
        }
        $iniChanged = $false
        $restoredWindowParts = @()

        if (-not $alreadyPatched) {
            $gpuList = @()
            try {
                $gpuList = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { [string]$_.Name } | Where-Object { $_ })
            }
            catch { }
            $gpu = ($gpuList -join "; ")
            if (-not $gpu) { $gpu = "не определён" }
            $basicPattern = 'Basic Display|Basic Render|Standard VGA|Remote Display|Базовый видеоадаптер|Базовый дисплей|Стандартный VGA|Удал[её]нный рабочий стол'
            $isBasicDisplay = ($gpuList.Count -gt 0) -and (@($gpuList | Where-Object { $_ -notmatch $basicPattern }).Count -eq 0)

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
                if (Set-IniValueInDoc -Document $iniDoc -Section "Engine.Engine" -Key "GameRenderDevice" -Value $chosen.Device) { $iniChanged = $true }
                $client = "WinDrv.WindowsClient"
                if (Set-IniValueInDoc -Document $iniDoc -Section $client -Key "FullscreenViewportX" -Value "$($chosen.Width)") { $iniChanged = $true }
                if (Set-IniValueInDoc -Document $iniDoc -Section $client -Key "FullscreenViewportY" -Value "$($chosen.Height)") { $iniChanged = $true }
                if (Set-IniValueInDoc -Document $iniDoc -Section $client -Key "FullscreenColorBits" -Value "32") { $iniChanged = $true }
                if (Set-IniValueInDoc -Document $iniDoc -Section $client -Key "StartupFullscreen" -Value "True") { $iniChanged = $true }
                if ($chosen.Dll -eq "D3D9Drv.dll") {
                    if (Set-IniValueInDoc -Document $iniDoc -Section "D3D9Drv.D3D9RenderDevice" -Key "SwapInterval" -Value "0") { $iniChanged = $true }
                }
                elseif ($chosen.Dll -eq "XOpenGLDrv.dll") {
                    if (Set-IniValueInDoc -Document $iniDoc -Section "XOpenGLDrv.XOpenGLRenderDevice" -Key "UseVSync" -Value "Off") { $iniChanged = $true }
                    if (Set-IniValueInDoc -Document $iniDoc -Section "XOpenGLDrv.XOpenGLRenderDevice" -Key "SwapInterval" -Value "0") { $iniChanged = $true }
                }
                Write-Host "Рендерер: $($chosen.Device), $($chosen.Width)x$($chosen.Height), vsync off." -ForegroundColor Green
            }
            else {
                Write-Host "Рендереры не найдены, рендерер не изменён." -ForegroundColor Yellow
            }
        }
        else {
            $currentRenderer = Get-IniValueFromDoc $iniDoc "Engine.Engine" "GameRenderDevice"
            if ($currentRenderer) {
                Write-Host "Патч 469 уже установлен: рендерер не меняю ($currentRenderer)." -ForegroundColor Green
            }
        }

        if ($legacyRussian -and (Test-Path (Join-Path $GamePath "SystemLocalized\rut"))) {
            if (Set-IniValueInDoc -Document $iniDoc -Section "Engine.Engine" -Key "Language" -Value "rut") { $iniChanged = $true }
        }

        if ($legacyIniPath) {
            $oldDoc = Read-IniDocument -Path $legacyIniPath -Legacy

            # Возвращаем параметры окна и экрана из конфига до патча (рендерер 469 остаётся текущим).
            $windowKeys = @(
                "WindowedViewportX", "WindowedViewportY", "WindowedColorBits",
                "FullscreenViewportX", "FullscreenViewportY", "FullscreenColorBits",
                "Brightness", "StartupFullscreen"
            )
            foreach ($key in $windowKeys) {
                $value = Get-IniValueFromDoc $oldDoc "WinDrv.WindowsClient" $key
                if ($null -eq $value -or $value -eq "") { continue }

                $valid = $true
                if ($key -match 'Viewport[XY]$') {
                    $n = 0
                    if (-not [int]::TryParse($value, [ref]$n) -or $n -lt 320 -or $n -gt 8192) { $valid = $false }
                }
                elseif ($key -match 'ColorBits$') {
                    if ($value -notin @("16", "32")) { $valid = $false }
                }
                elseif ($key -eq "StartupFullscreen") {
                    if ($value -notmatch '^(?i:true|false)$') { $valid = $false }
                }
                elseif ($key -eq "Brightness") {
                    $d = 0.0
                    if (-not [double]::TryParse($value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { $valid = $false }
                }
                if (-not $valid) { continue }

                if (Set-IniValueInDoc -Document $iniDoc -Section "WinDrv.WindowsClient" -Key $key -Value $value) { $iniChanged = $true }
                if ($key -in @("FullscreenViewportX", "FullscreenViewportY")) {
                    $restoredWindowParts += "$key=$value"
                }
            }

            # GUIScale 436 -> ConfiguredGUIScale 469; AutoGUIScale выключаем,
            # иначе 469 масштабирует меню от DPI Windows (125-150% и т.п.).
            $oldGuiScale = Get-IniValueFromDoc $oldDoc "UMenu.UMenuRootWindow" "GUIScale"
            $guiScale = 1.0
            if ($oldGuiScale) {
                $d = 0.0
                if ([double]::TryParse($oldGuiScale.Replace(",", "."), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d) -and $d -ge 0.5 -and $d -le 3.0) {
                    $guiScale = $d
                }
            }
            $guiScaleText = $guiScale.ToString("0.000000", [Globalization.CultureInfo]::InvariantCulture)
            if (Set-IniValueInDoc -Document $iniDoc -Section "UMenu.UMenuRootWindow" -Key "ConfiguredGUIScale" -Value $guiScaleText) { $iniChanged = $true }
            if (Set-IniValueInDoc -Document $iniDoc -Section "UMenu.UMenuRootWindow" -Key "AutoGUIScale" -Value "False") { $iniChanged = $true }

            # Мастер первого запуска 469 больше не нужен: он бы вернул 1024x768/Cursor.
            if (Set-IniValueInDoc -Document $iniDoc -Section "FirstRun" -Key "FirstRun" -Value "469") { $iniChanged = $true }
        }
        elseif ($alreadyPatched) {
            $currentScale = Get-IniValueFromDoc $iniDoc "UMenu.UMenuRootWindow" "ConfiguredGUIScale"
            if ($null -eq $currentScale -or $currentScale -eq "") { $currentScale = "1.000000" }
            if (Set-IniValueInDoc -Document $iniDoc -Section "UMenu.UMenuRootWindow" -Key "ConfiguredGUIScale" -Value $currentScale) { $iniChanged = $true }
            if (Set-IniValueInDoc -Document $iniDoc -Section "UMenu.UMenuRootWindow" -Key "AutoGUIScale" -Value "False") { $iniChanged = $true }
            # Патч уже стоял до запуска скрипта: мастер 469 не должен перезаписать
            # выставленные здесь Raw Input и масштаб интерфейса.
            if (Set-IniValueInDoc -Document $iniDoc -Section "FirstRun" -Key "FirstRun" -Value "469") { $iniChanged = $true }
        }

        if ($alreadyPatched -or $legacyIniPath) {
            # Raw Input вместо устаревшего Cursor (он использует низкое разрешение курсора и ускорение Windows).
            $inputSettings = @(
                @{ Key = "UseRawHIDInput"; Value = "True" },
                @{ Key = "UseDirectInput"; Value = "False" },
                @{ Key = "UseLegacyCursorInput"; Value = "False" },
                @{ Key = "NoEnhancedPointerPrecision"; Value = "True" },
                @{ Key = "RawEnhancedPointerPrecision"; Value = "False" },
                @{ Key = "DirectEnhancedPointerPrecision"; Value = "False" }
            )
            foreach ($item in $inputSettings) {
                if (Set-IniValueInDoc -Document $iniDoc -Section "WinDrv.WindowsClient" -Key $item.Key -Value $item.Value) { $iniChanged = $true }
            }
        }

        if ($iniChanged) {
            Save-IniDocument -Path $iniPath -Document $iniDoc
        }

        # Восстановление профиля/сохранений из VirtualStore.
        $userResult = $null
        $saveResult = $null
        $anythingChanged = $iniChanged

        if ($virtualStoreRoot -or $legacyIniPath) {
            $userResult = Merge-LegacyUserIni -SystemDir $systemDir -VirtualStoreRoot $virtualStoreRoot
            if ($userResult.Changed) { $anythingChanged = $true }

            $oldSaveDirs = Get-OldSaveDirs -LegacyIniPath $legacyIniPath -VirtualStoreRoot $virtualStoreRoot
            $saveResult = Copy-MissingLegacySaves -GamePath $GamePath -OldSaveDirs $oldSaveDirs
            if ($saveResult.Copied -gt 0) { $anythingChanged = $true }
        }

        # Встроенное масштабирование шрифтов 469 выключаем: возвращаем статичные шрифты 436.
        if (Test-Path -LiteralPath $userIniPath) {
            $userDoc = Read-IniDocument -Path $userIniPath
            $fontChanged = $false
            if (Set-IniValueInDoc -Document $userDoc -Section "Botpack.FontInfo" -Key "bEnableInGameScaling" -Value "False") { $fontChanged = $true }
            if (Set-IniValueInDoc -Document $userDoc -Section "Botpack.FontInfo" -Key "InGameScalingFactor" -Value "1.000000") { $fontChanged = $true }
            if ($fontChanged) {
                Save-IniDocument -Path $userIniPath -Document $userDoc
                $anythingChanged = $true
            }
        }

        if ($anythingChanged) {
            if (-not $backupRoot -or -not (Test-Path -LiteralPath $backupRoot)) {
                $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
                $candidateBackup = Join-Path $systemDir "_ut99boost_backup_$stamp"
                $suffix = 2
                while (Test-Path -LiteralPath $candidateBackup) {
                    $candidateBackup = Join-Path $systemDir ("_ut99boost_backup_$stamp-$suffix")
                    $suffix++
                }
                New-Item -ItemType Directory -Force -Path $candidateBackup | Out-Null
                $backupRoot = $candidateBackup
            }
            try {
                $snapIni = Join-Path $backupRoot "UnrealTournament.ini.before-repair"
                if (-not (Test-Path -LiteralPath $snapIni)) {
                    [IO.File]::WriteAllBytes($snapIni, $iniOriginalBytes)
                }
                if ($userOriginalBytes) {
                    $snapUser = Join-Path $backupRoot "User.ini.before-repair"
                    if (-not (Test-Path -LiteralPath $snapUser)) {
                        [IO.File]::WriteAllBytes($snapUser, $userOriginalBytes)
                    }
                }
            }
            catch { }
        }

        # --- Понятный итог по восстановлению ---
        if ($legacyIniPath -and $restoredWindowParts.Count -gt 0) {
            Write-Host ("Параметры окна возвращены из старого конфига: " + ($restoredWindowParts -join ", ")) -ForegroundColor Green
        }
        else {
            $finalX = Get-IniValueFromDoc $iniDoc "WinDrv.WindowsClient" "FullscreenViewportX"
            $finalY = Get-IniValueFromDoc $iniDoc "WinDrv.WindowsClient" "FullscreenViewportY"
            if ($finalX -and $finalY) { Write-Host "Разрешение: ${finalX}x${finalY}." }
        }
        $finalScale = Get-IniValueFromDoc $iniDoc "UMenu.UMenuRootWindow" "ConfiguredGUIScale"
        $finalAuto = Get-IniValueFromDoc $iniDoc "UMenu.UMenuRootWindow" "AutoGUIScale"
        $finalRaw = Get-IniValueFromDoc $iniDoc "WinDrv.WindowsClient" "UseRawHIDInput"
        if ($finalScale) {
            Write-Host "Интерфейс: GUIScale=${finalScale}, AutoGUIScale=${finalAuto}; шрифты HUD без доп. масштабирования." -ForegroundColor Green
        }
        if ($finalRaw -ieq "True") {
            Write-Host "Ввод мыши: Raw Input (UseRawHIDInput=True)." -ForegroundColor Green
        }

        if ($userResult -and $userResult.Found) {
            if ($userResult.Changed) {
                if ($userResult.FullRestore) {
                    Write-Host "Профиль и список сохранений восстановлены из старого User.ini (слотов: $($userResult.OldSlotCount))." -ForegroundColor Green
                }
                else {
                    Write-Host "User.ini дополнен недостающими старыми настройками." -ForegroundColor Green
                }
            }
            else {
                Write-Host "Старый профиль User.ini уже на месте — изменений не требуется." -ForegroundColor Green
            }
        }
        elseif ($virtualStoreRoot) {
            Write-Host "Старый User.ini в VirtualStore не найден — список сохранений не переносился." -ForegroundColor Yellow
        }

        if ($saveResult) {
            if ($saveResult.Copied -gt 0) {
                Write-Host "Сохранения: скопировано файлов .usa — $($saveResult.Copied) (папка Save)." -ForegroundColor Green
            }
            elseif ($saveResult.Existing -gt 0) {
                Write-Host "Сохранения .usa уже есть в папке Save — копирование не требуется." -ForegroundColor Green
            }
            else {
                Write-Host "Файлы старых сохранений .usa не найдены." -ForegroundColor Yellow
            }
        }

        if (-not $anythingChanged) {
            Write-Host "Старые настройки уже применены — изменений не требуется." -ForegroundColor Green
        }
        else {
            Write-Host "Бэкап конфигов до изменений: $backupRoot (*.before-repair)" -ForegroundColor Green
        }
    }
}

# --- 7. Права на запись для игры -------------------------------------------

Write-Step "Права на запись для игры"
if (Grant-GameWriteAccess $GamePath) {
    Write-Host "Готово: обычный пользователь может писать в папку игры (конфиг, сохранения, мастер запуска)." -ForegroundColor Green
}
else {
    Write-Host "Не удалось выдать права на запись в папку игры." -ForegroundColor Yellow
    Write-Host "Если мастер первого запуска зависнет на 'Detecting 3D video devices' — подожди ~1.5 минуты или запусти игру от администратора." -ForegroundColor Yellow
}

# --- 8. Итог ---------------------------------------------------------------

Write-Step "Готово"
Write-Host "Запуск: $exePath" -ForegroundColor Green
Write-Host ""
$wizardExpected = (-not $alreadyPatched) -and (-not $legacyIniPath)
if ($SkipIniTweak -and -not $alreadyPatched) { $wizardExpected = $true }
if ($wizardExpected) {
    Write-Host "Первый запуск после патча:" -ForegroundColor Yellow
    Write-Host "  появится окно Unreal Tournament First-Time Configuration — нажимай Next >, в конце Run!."
    Write-Host "  В мастере выбери мышку Raw Input (Необработанный ввод), а не Cursor."
}
else {
    Write-Host "Первый запуск после патча:" -ForegroundColor Green
    Write-Host "  мастер первого запуска не появится — игра сразу откроется с восстановленными настройками."
}
Write-Host ""
Write-Host "Если FPS всё ещё низкий:" -ForegroundColor Yellow
Write-Host "  1. Options -> Preferences -> Video -> Renderer: попробуй XOpenGL или SoftDrv."
Write-Host "  2. Поставь разрешение 800x600."
Write-Host "  3. Закрой браузер и фоновые программы."
Write-Host ""
Write-Host "Откат: верни файлы из System\_ut99boost_backup_* на место."
