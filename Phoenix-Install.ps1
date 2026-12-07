#Requires -Version 5.1
<#
.SYNOPSIS
    One-click installer for Discord Phoenix + Sunbird on a fresh Windows machine.

.DESCRIPTION
    Installs the Discord build Sunbird currently supports, plus the Sunbird
    launcher that opens its access gate. Everything is hash-verified before it
    runs. Re-running updates in place and keeps the login.

    What it does:
      1. Downloads Discord's own Phoenix setup (pinned SHA-256) and runs it.
      2. Verifies the installed Discord.exe is signed by Discord Inc.
      3. Downloads the Sunbird launcher and verifies it against Sunbird's
         published CRC-32 manifest (falls back to a pinned SHA-256 offline).
      4. Writes launcher.conf so login auto-start and loader auto-update are
         whatever you asked for, before the first launch.
      5. Starts Sunbird once and checks phoenix.dll is really loaded.

.PARAMETER Interactive
    Click through Discord's setup GUI instead of passing --silent.

.PARAMETER AutoStart
    Start Sunbird at login. Off by default.

.PARAMETER NoAutoUpdate
    Stop Sunbird from downloading a new phoenix.dll on every launch. Off by
    default, because the loader only keeps working if it can follow Discord
    builds.

.PARAMETER DryRun
    Download and verify everything, install nothing. Use this first on a
    machine you care about.

.PARAMETER Uninstall
    Remove Sunbird and Phoenix. Discord's own data folder is left alone.

.PARAMETER SetupPath
    Use an already downloaded windows-x64-setup.exe instead of fetching one.

.PARAMETER SunbirdPath
    Use an already downloaded sunbird-windows-x86_64.exe instead of fetching one.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-DiscordPhoenix.ps1 -DryRun

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-DiscordPhoenix.ps1

.NOTES
    Phoenix is Discord's unreleased internal client and Sunbird is a
    third-party client mod that patches its access gate. Using it is a Discord
    ToS risk that no checksum can remove. Read what you are running.
#>
[CmdletBinding()]
param(
    [switch]$Interactive,
    [switch]$AutoStart,
    [switch]$NoAutoUpdate,
    [switch]$DryRun,
    [switch]$Uninstall,
    [string]$SetupPath,
    [string]$SunbirdPath,
    [string]$DownloadDir = (Join-Path $env:TEMP 'phoenix-oneclick')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# --- pinned artifacts -------------------------------------------------------
# Discord Phoenix setup, 0.1.0.2498 (the build Sunbird supports for Windows).
$SetupUrl = 'https://dl.redeem.saarland/desktop/gd033504/windows-x64-setup.exe'
$SetupSha256 = '99ad256dff7a22e513b7c015e840338e3dae870741c6db2848259089462528f8'
$SetupSize = 273799449

# Sunbird launcher. version.json is the live authority; this is the offline
# fallback if it cannot be read.
$SunbirdUrl = 'https://github.com/sunbird-tools/sunbird/releases/latest/download/sunbird-windows-x86_64.exe'
$SunbirdSha256Fallback = 'bfdd6cc82999ccf58f8c82c5bd45108658bd3ba974de871abb0cdccd67e2bcd7'
$VersionUrl = 'https://assets.sunbird.tools/version.json'
$SunbirdAsset = 'sunbird-windows-x86_64.exe'

$PhoenixApp = Join-Path $env:LOCALAPPDATA 'DiscordPhoenix\app'
$SunbirdHome = Join-Path $env:LOCALAPPDATA 'Sunbird'
$SunbirdConf = Join-Path $env:LOCALAPPDATA 'DiscordPhoenix\sunbird\launcher.conf'

# --- helpers ----------------------------------------------------------------

function Write-Step {
    param([int]$N, [string]$Text)
    Write-Host ''
    Write-Host ("[{0}] {1}" -f $N, $Text) -ForegroundColor Cyan
}

function Write-Ok   { param([string]$T) Write-Host "    OK    $T" -ForegroundColor Green }
function Write-Warn { param([string]$T) Write-Host "    WARN  $T" -ForegroundColor Yellow }
function Write-Fail { param([string]$T) Write-Host "    FAIL  $T" -ForegroundColor Red }

function Get-Sha256 {
    param([string]$Path)
    (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-Crc32 {
    param([string]$Path)
    # .NET has no CRC-32; zlib's polynomial is small enough to do here.
    # Every accumulator is forced to [uint32] because PowerShell widens
    # 0xEDB88320 and 0xFFFFFFFF to Int64/Int32, which then fails to cast back.
    # Every constant is parsed, not written as a hex literal: PowerShell reads
    # 0xEDB88320 as a negative Int32 and then the cast to UInt32 fails.
    $poly = [uint32]::Parse('3988292384')   # 0xEDB88320
    $all = [uint32]::Parse('4294967295')    # 0xFFFFFFFF
    $table = New-Object 'uint32[]' 256
    for ($i = 0; $i -lt 256; $i++) {
        $c = [uint32]$i
        for ($k = 0; $k -lt 8; $k++) {
            if ($c -band 1) { $c = [uint32]($poly -bxor ($c -shr 1)) }
            else            { $c = [uint32]($c -shr 1) }
        }
        $table[$i] = $c
    }
    $crc = [uint32]4294967295          # 0xFFFFFFFF
    $stream = [IO.File]::OpenRead($Path)
    try {
        $buffer = New-Object 'byte[]' (1MB)
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            for ($i = 0; $i -lt $read; $i++) {
                $idx = [int](($crc -bxor $buffer[$i]) -band 0xFF)
                $crc = [uint32]($table[$idx] -bxor ($crc -shr 8))
            }
        }
    }
    finally { $stream.Dispose() }
    [uint32]($crc -bxor [uint32]4294967295)
}

function Get-Remote {
    param([string]$Url, [string]$Out)
    # curl.exe ships with Windows 10 1803+ and handles GitHub's redirect to a
    # second host better than Invoke-WebRequest on 5.1.
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & $curl.Source --fail --location --retry 3 --retry-delay 2 --silent --show-error --max-time 1800 --output $Out $Url
        if ($LASTEXITCODE -eq 0 -and (Test-Path $Out) -and (Get-Item $Out).Length -gt 0) { return }
        Remove-Item $Out -Force -ErrorAction SilentlyContinue
    }
    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Out -MaximumRedirection 10 `
        -Headers @{ 'User-Agent' = 'phoenix-oneclick' }
    if (-not (Test-Path $Out) -or (Get-Item $Out).Length -eq 0) {
        throw "download produced no data: $Url"
    }
}

function Assert-Hash {
    param([string]$Path, [string]$Expected, [string]$What)
    $actual = Get-Sha256 $Path
    if ($actual -ne $Expected.ToLowerInvariant()) {
        throw "$What SHA-256 mismatch. expected $Expected, got $actual"
    }
    Write-Ok "$What SHA-256 $($actual.Substring(0,16))..."
}

# --- preflight --------------------------------------------------------------

Write-Host ''
Write-Host 'Discord Phoenix + Sunbird, one-click installer' -ForegroundColor White
Write-Host '-----------------------------------------------' -ForegroundColor DarkGray

Write-Step 0 'Preflight'

if (-not [Environment]::Is64BitOperatingSystem) {
    throw 'This needs 64-bit Windows.'
}
if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
    throw 'ARM64 Windows is not wired up here. Use the x64 machine or Sunbird''s site.'
}
Write-Ok "Windows $([Environment]::OSVersion.Version), $($env:PROCESSOR_ARCHITECTURE)"

$build = [Environment]::OSVersion.Version.Build
if ($build -lt 17763) { Write-Warn "Windows build $build is older than Phoenix expects (10 1809+)." }
else { Write-Ok "Windows build $build" }

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
    Write-Warn 'Could not force TLS 1.2; downloads may fail on old Windows PowerShell.'
}

New-Item -ItemType Directory -Force -Path $DownloadDir | Out-Null
Write-Ok "Working folder $DownloadDir"

# --- uninstall --------------------------------------------------------------

if ($Uninstall) {
    Write-Step 1 'Uninstall'

    $sunbirdExe = Join-Path $SunbirdHome 'sunbird.exe'
    if (Test-Path $sunbirdExe) {
        Write-Host '    running sunbird.exe --uninstall'
        Start-Process -FilePath $sunbirdExe -ArgumentList '--uninstall' -Wait
        Write-Ok 'Sunbird removed (or its remaining files reported a running process)'
    } else {
        Write-Ok 'Sunbird was not installed'
    }

    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DiscordPhoenix'
    if (Test-Path $key) {
        $cmd = (Get-ItemProperty $key).QuietUninstallString
        if (-not $cmd) { $cmd = (Get-ItemProperty $key).UninstallString }
        if ($cmd) {
            $exe = ($cmd -split '"')[1]
            if (-not $exe) { $exe = ($cmd -split ' ')[0] }
            if (Test-Path $exe) {
                Write-Host "    running $exe --uninstall --silent"
                Start-Process -FilePath $exe -ArgumentList '--uninstall','--silent' -Wait
                Write-Ok 'Phoenix uninstaller finished'
            }
        }
    } else {
        $manual = Join-Path $env:LOCALAPPDATA 'DiscordPhoenix'
        if (Test-Path $manual) {
            Get-Process -Name DiscordCanary,DiscordDevelopment,Discord -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -like "*DiscordPhoenix*" } | Stop-Process -Force -ErrorAction SilentlyContinue
            Remove-Item $manual -Recurse -Force -ErrorAction SilentlyContinue
            Write-Ok "Removed $manual"
        } else {
            Write-Ok 'Phoenix was not installed'
        }
    }

    Write-Host ''
    Write-Host 'Done. Your Discord login and normal Discord install were not touched.' -ForegroundColor Green
    return
}

# --- step 1: Discord Phoenix -------------------------------------------------

Write-Step 1 'Discord Phoenix setup'

$setup = $SetupPath
if ($setup) {
    if (-not (Test-Path $setup)) { throw "SetupPath not found: $setup" }
    Write-Ok "Using local $setup"
} else {
    $setup = Join-Path $DownloadDir 'windows-x64-setup.exe'
    if ((Test-Path $setup) -and (Get-Item $setup).Length -eq $SetupSize) {
        Write-Ok 'Reusing the setup already in the working folder'
    } else {
        Write-Host "    downloading $SetupUrl"
        Get-Remote -Url $SetupUrl -Out $setup
        Write-Ok "$([math]::Round((Get-Item $setup).Length / 1MB, 1)) MB"
    }
}

Assert-Hash -Path $setup -Expected $SetupSha256 -What 'setup'

$ver = (Get-Item $setup).VersionInfo
Write-Ok "version $($ver.FileVersion), product '$($ver.ProductName)'"

function Test-PhoenixInstalled {
    if (-not (Test-Path $PhoenixApp)) { return $false }
    return [bool](Get-ChildItem $PhoenixApp -Filter 'Discord*.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '*Helper*' -and $_.Name -notlike '*Crash*' })
}

if ($DryRun) {
    Write-Warn 'DryRun: not running the setup'
} else {
    if (-not $Interactive) {
        Write-Host '    running setup with --silent'
        $proc = Start-Process -FilePath $setup -ArgumentList '--silent' -PassThru
        $deadline = (Get-Date).AddMinutes(15)
        $installed = $false
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 3
            if (Test-PhoenixInstalled) { $installed = $true; break }
            if ($proc.HasExited) { break }
        }
        if ($installed) {
            Write-Ok 'silent install finished'
        } else {
            Write-Warn "silent install did not produce a client (exit $(if ($proc.HasExited) { $proc.ExitCode } else { 'running' }))"
            Write-Warn 'opening the GUI; click through it'
            Start-Process -FilePath $setup -Wait
        }
    } else {
        Write-Host '    running setup GUI'
        Start-Process -FilePath $setup -Wait
    }

    if (-not (Test-PhoenixInstalled)) {
        throw "Phoenix did not install into $PhoenixApp"
    }
    Write-Ok "installed into $PhoenixApp"
}

# --- step 2: verify Discord's signature --------------------------------------

Write-Step 2 'Verify the installed client'

# Phoenix names its executable in discord-packaging.json (it was Discord.exe in
# 2498 and DiscordCanary.exe in the 2.0.x canary builds). Fall back to the
# first Discord*.exe only when that file is missing.
$exePath = $null
$packaging = Join-Path $PhoenixApp 'discord-packaging.json'
if (Test-Path $packaging) {
    try {
        $runtime = (Get-Content $packaging -Raw | ConvertFrom-Json).runtime_executable
        if ($runtime) {
            $candidate = Join-Path $PhoenixApp $runtime
            if (Test-Path $candidate) { $exePath = $candidate }
        }
    } catch {
        Write-Warn "discord-packaging.json unreadable: $($_.Exception.Message)"
    }
}
if (-not $exePath -and (Test-Path (Join-Path $PhoenixApp 'Discord.exe'))) {
    $exePath = Join-Path $PhoenixApp 'Discord.exe'
}
if (-not $exePath) {
    $exePath = Get-ChildItem $PhoenixApp -Filter 'Discord*.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '*Helper*' -and $_.Name -notlike '*Crash*' } |
        Sort-Object Length -Descending |
        Select-Object -First 1 -ExpandProperty FullName
}

if ($exePath -and (Test-Path $exePath)) {
    Write-Ok "client $(Split-Path -Leaf $exePath)"
    $sig = Get-AuthenticodeSignature $exePath
    if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Discord Inc\.') {
        Write-Ok "signed by Discord Inc. ($($sig.Status))"
    } else {
        Write-Fail "signature is not Discord Inc.: $($sig.Status)"
        Write-Warn 'Stop here if you did not expect that. Nothing else has been installed.'
        throw 'signature check failed'
    }
    $fv = (Get-Item $exePath).VersionInfo.FileVersion
    Write-Ok "file version $fv"
    if ($fv -and $fv.StartsWith('0.1.0.')) {
        Write-Warn "build $fv is the older 0.1.0 line; Sunbird still opens its gate."
    }
} elseif ($DryRun) {
    Write-Warn 'DryRun: nothing installed to verify'
} else {
    throw 'no Discord executable found to verify'
}

# --- step 3: Sunbird launcher ------------------------------------------------

Write-Step 3 'Sunbird launcher'

$sunbird = $SunbirdPath
if ($sunbird) {
    if (-not (Test-Path $sunbird)) { throw "SunbirdPath not found: $sunbird" }
    Write-Ok "Using local $sunbird"
} else {
    $sunbird = Join-Path $DownloadDir $SunbirdAsset
    Remove-Item $sunbird -Force -ErrorAction SilentlyContinue
    Write-Host "    downloading $SunbirdUrl"
    Get-Remote -Url $SunbirdUrl -Out $sunbird
    Write-Ok "$([math]::Round((Get-Item $sunbird).Length / 1KB, 0)) KB"
}

# Trust the live manifest when it is reachable, because it tracks releases.
$expectedCrc = $null
$expectedLoader = $null
try {
    $manifest = Get-Remote -Url $VersionUrl -Out (Join-Path $DownloadDir 'version.json')
    $json = Get-Content (Join-Path $DownloadDir 'version.json') -Raw | ConvertFrom-Json
    if ($json.launcher_crcs.$SunbirdAsset) { $expectedCrc = [uint32]$json.launcher_crcs.$SunbirdAsset }
    $expectedLoader = $json.loader
} catch {
    Write-Warn "version.json unavailable ($($_.Exception.Message)); using the pinned hash"
}

if ($expectedCrc -ne $null) {
    $crc = Get-Crc32 -Path $sunbird
    if ($crc -ne $expectedCrc) {
        Write-Warn "CRC-32 $crc != published $expectedCrc, checking the pinned SHA-256"
        Assert-Hash -Path $sunbird -Expected $SunbirdSha256Fallback -What 'launcher'
    } else {
        Write-Ok "CRC-32 $crc matches Sunbird's manifest (loader $expectedLoader)"
    }
} else {
    Assert-Hash -Path $sunbird -Expected $SunbirdSha256Fallback -What 'launcher'
}

# --- step 4: startup config before the first launch --------------------------

Write-Step 4 'Startup settings'

$autoStartValue  = if ($AutoStart) { 'true' } else { 'false' }
$autoUpdateValue = if ($NoAutoUpdate) { 'false' } else { 'true' }

$confText = @(
    'onboarded=true'
    "auto_start=$autoStartValue"
    'start_minimized=false'
    "auto_update=$autoUpdateValue"
    'patch_build_expiry=true'
    'developer_mode=false'
) -join "`n"

if ($DryRun) {
    Write-Warn 'DryRun: would write launcher.conf'
    Write-Host $confText -ForegroundColor DarkGray
} else {
    $confDir = Split-Path -Parent $SunbirdConf
    New-Item -ItemType Directory -Force -Path $confDir | Out-Null
    if ((Test-Path $SunbirdConf) -and (Get-Content $SunbirdConf -Raw) -eq $confText.TrimEnd()) {
        Write-Ok 'launcher.conf already as requested'
    } else {
        Set-Content -Path $SunbirdConf -Value $confText -Encoding ascii -NoNewline
        Write-Ok "wrote $SunbirdConf"
    }
    Write-Ok "auto_start=$autoStartValue  auto_update=$autoUpdateValue  patch_build_expiry=true"
}

# --- step 5: install Sunbird and launch --------------------------------------

Write-Step 5 'Install Sunbird and launch'

if ($DryRun) {
    Write-Warn 'DryRun: not launching Sunbird'
    Write-Host ''
    Write-Host 'DryRun finished. Everything downloaded and verified.' -ForegroundColor Green
    Write-Host "Run again without -DryRun to install from $DownloadDir." -ForegroundColor Green
    return
}

# A first run from outside %LOCALAPPDATA%\Sunbird copies itself there and adds
# shortcuts; a run from inside it just starts Discord.
$target = if (Test-Path (Join-Path $SunbirdHome 'sunbird.exe')) {
    Join-Path $SunbirdHome 'sunbird.exe'
} else {
    $sunbird
}

Get-Process -Name DiscordCanary,DiscordDevelopment -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -like "*DiscordPhoenix*" } |
    ForEach-Object { Write-Warn "closing running Phoenix pid $($_.Id)"; Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 2

Write-Host "    starting $target"
Start-Process -FilePath $target | Out-Null

$deadline = (Get-Date).AddSeconds(120)
$loaded = $null
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    foreach ($proc in (Get-Process -ErrorAction SilentlyContinue)) {
        if ($proc.ProcessName -notlike 'Discord*') { continue }
        try {
            if ($proc.Modules | Where-Object { $_.ModuleName -eq 'phoenix.dll' }) { $loaded = $proc; break }
        } catch { }
    }
    if ($loaded) { break }
}

Write-Host ''
if ($loaded) {
    Write-Ok "phoenix.dll is loaded in pid $($loaded.Id)"
    Write-Host ''
    Write-Host 'Installed.' -ForegroundColor Green
    Write-Host "  Phoenix : $PhoenixApp"
    Write-Host "  Sunbird : $SunbirdHome"
    Write-Host '  Plugins : Discord > Settings > Sunbird'
    Write-Host ''
    Write-Host 'Notes' -ForegroundColor Yellow
    Write-Host '  - The Phoenix build expires; patch_build_expiry keeps it connecting.'
    Write-Host '  - Uninstall: run this script again with -Uninstall.'
    Write-Host '  - Client mods and the Phoenix gate are a Discord ToS risk.'
} else {
    Write-Fail 'Sunbird started but phoenix.dll never loaded.'
    Write-Host '  Check %LOCALAPPDATA%\Sunbird for sunbird.exe and phoenix.dll,' -ForegroundColor Yellow
    Write-Host '  then run sunbird.exe by hand and read the message it shows.' -ForegroundColor Yellow
    exit 1
}
