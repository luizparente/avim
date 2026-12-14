<#
.SYNOPSIS
    aVim quick installer for Windows.

.DESCRIPTION
    Downloads the aVim source from GitHub to a temporary folder, builds and
    installs it there like scripts\install\install.ps1 does, sets the
    environment variables so that `avim` starts it from any terminal, and
    removes the temporary folder.  You do not need to have the source code, or
    any build tool, beforehand.

    Run it in PowerShell with:
      irm https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.ps1 | iex

    Options cannot be given that way, use these environment variables instead:
      AVIM_PREFIX   where to install (default: %LOCALAPPDATA%\avim)
      AVIM_REPO     GitHub repository to download (default: luizparente/avim)
      AVIM_REF      branch, tag or commit to download (default: master)
      AVIM_NODEPS   set to 1 to not install MSYS2 and the compiler
      AVIM_NOPATH   set to 1 to not change the user environment variables

    Or save the script and give it parameters:
      powershell -ExecutionPolicy Bypass -File quick_install.ps1 -Prefix D:\tools\avim
#>
param(
    [string]$Repo = $(if ($env:AVIM_REPO) { $env:AVIM_REPO } else { 'luizparente/avim' }),
    [string]$Ref = $(if ($env:AVIM_REF) { $env:AVIM_REF } else { 'master' }),
    [string]$Prefix = $env:AVIM_PREFIX,
    [switch]$NoDeps = ($env:AVIM_NODEPS -eq '1'),
    [switch]$NoPath = ($env:AVIM_NOPATH -eq '1')
)

# No `exit` anywhere in this script: it is usually run with `iex`, and `exit`
# would close the window of the user.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# For testing, AVIM_ARCHIVE_URL can point at any .zip of the source tree.
$Url = if ($env:AVIM_ARCHIVE_URL) { $env:AVIM_ARCHIVE_URL } else { "https://github.com/$Repo/archive/$Ref.zip" }

# A progress bar for the download.  (install.ps1 has its own for the build; this
# script cannot use scripts\lib\common.ps1, which is part of the download.)
$tty = $false
try { $tty = ((-not [Console]::IsOutputRedirected) -and ($Host.Name -eq 'ConsoleHost')) } catch { }
$barFull = [string][char]0x2588
$barEmpty = [string][char]0x2591
$barDone = [string][char]0x221A
if ($env:AVIM_ASCII) { $barFull = '#'; $barEmpty = '-'; $barDone = 'v' }
$spinI = 0

function Show-DownloadBar([int]$Pct, [string]$Text) {
    $cols = 80
    try { $w = $Host.UI.RawUI.WindowSize.Width; if ($w -ge 40) { $cols = $w } } catch { }
    $w = [Math]::Max(10, [Math]::Min(36, $cols - 34))
    $filled = [int][Math]::Floor($Pct * $w / 100)
    $script:spinI = ($script:spinI + 1) % 4
    $spin = if ($Pct -ge 100) { $barDone } else { '|/-\'[$script:spinI] }
    $rest = ('] {0,3}% {1} {2}' -f $Pct, $spin, $Text).PadRight($cols - $w - 3)
    Write-Host -NoNewline "`r["
    Write-Host -NoNewline ($barFull * $filled) -ForegroundColor Green
    Write-Host -NoNewline ($barEmpty * ($w - $filled)) -ForegroundColor DarkGray
    Write-Host -NoNewline $rest
}

# Download a file and show how far it is.  GitHub does not always say how big the
# download is; then the bar fills up the more has arrived.
function Get-File([string]$From, [string]$To) {
    $req = [Net.WebRequest]::Create($From)
    $res = $req.GetResponse()
    try {
        $total = $res.ContentLength
        $in = $res.GetResponseStream()
        $out = [IO.File]::Create($To)
        try {
            $buf = New-Object byte[] 65536
            $got = 0L
            $last = [DateTime]::MinValue
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                $got += $n
                if ($tty -and (([DateTime]::Now - $last).TotalMilliseconds -ge 100)) {
                    $last = [DateTime]::Now
                    $pct = if ($total -gt 0) { [int](100 * $got / $total) } else { [int](95 * $got / ($got + 12582912)) }
                    Show-DownloadBar $pct ('{0:N1} MB' -f ($got / 1MB))
                }
            }
            if ($tty) { Show-DownloadBar 100 ('{0:N1} MB' -f ($got / 1MB)); Write-Host '' }
        } finally { $out.Dispose(); $in.Dispose() }
    } finally { $res.Close() }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("avim-install-" + [Guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'avim.zip'
    $src = Join-Path $tmp 'src'
    New-Item -ItemType Directory -Force -Path $src | Out-Null

    Write-Host "==> [1/3] Downloading $Url" -ForegroundColor Green
    try {
        Get-File $Url $zip
    } catch {
        if ($tty) { Write-Host '' }
        throw "could not download $Url (is the repository public, and does '$Ref' exist?)"
    }

    Write-Host '==> [2/3] Unpacking' -ForegroundColor Green
    # The tar.exe of Windows 10 and later (bsdtar) reads zip files and is much
    # faster than Expand-Archive.  Do not take another tar from the Path: the
    # one of Git cannot read zip files.
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (Test-Path $tar) {
        & $tar -xf $zip -C $src --strip-components=1
        if ($LASTEXITCODE -ne 0) { throw 'unpacking the download failed' }
    } else {
        $unpacked = Join-Path $tmp 'unpacked'
        Expand-Archive -Path $zip -DestinationPath $unpacked -Force
        $top = Get-ChildItem -Path $unpacked | Select-Object -First 1
        Move-Item -Path (Join-Path $top.FullName '*') -Destination $src -Force
    }

    $install = Join-Path $src 'scripts\install\install.ps1'
    if (-not (Test-Path $install)) {
        throw "the download has no scripts\install\install.ps1: is '$Ref' an aVim version with the installer?"
    }

    Write-Host '==> [3/3] Building and installing' -ForegroundColor Green
    # A child process, so that the execution policy does not matter and the
    # temporary folder can be removed afterwards.
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $install)
    if ($Prefix)  { $argList += @('-Prefix', $Prefix) }
    if ($NoDeps)  { $argList += '-NoDeps' }
    if ($NoPath)  { $argList += '-NoPath' }
    $self = (Get-Process -Id $PID).Path
    & $self @argList
    if ($LASTEXITCODE -ne 0) { throw 'the installation failed' }
} catch {
    Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
