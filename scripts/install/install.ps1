<#
.SYNOPSIS
    aVim installer for Windows.

.DESCRIPTION
    Builds aVim from the source tree this script is part of and installs it in a
    folder of its own (default: %LOCALAPPDATA%\avim), then puts that folder on
    your user PATH, so that `avim` starts it from any terminal.  A progress bar
    shows how far it is.

    Nothing has to be installed beforehand: when no MinGW-w64 compiler is found,
    MSYS2 is downloaded and unpacked in C:\msys64, together with the MinGW-w64
    gcc and make.  Programs running from C:\msys64 are ended while this is done.
    MSYS2 stays there when aVim is removed.

    The environment variables that are set, for your user only:
      AVIM_HOME   the install folder
      Path        gets the install folder added to the end

    Run it with:
      powershell -ExecutionPolicy Bypass -File scripts\install\install.ps1

    Remove it again with scripts\uninstall\uninstall.ps1.

.PARAMETER Prefix
    The folder to install in.  It must be used for aVim only.
    Default: $env:AVIM_PREFIX, else %LOCALAPPDATA%\avim.

.PARAMETER NoDeps
    Do not install MSYS2 and the compiler when they are missing.

.PARAMETER NoPath
    Do not change the user environment variables.

.PARAMETER Jobs
    Number of compiler jobs.  Default: the number of CPUs.
#>
param(
    [string]$Prefix = $(if ($env:AVIM_PREFIX) { $env:AVIM_PREFIX } else { Join-Path $env:LOCALAPPDATA 'avim' }),
    [switch]$NoDeps,
    [switch]$NoPath,
    [int]$Jobs = [Environment]::ProcessorCount
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Stamp = '.avim-install'
$script:BuildLog = Join-Path ([IO.Path]::GetTempPath()) ("avim-build-" + [Guid]::NewGuid().ToString('N') + '.log')
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

# Is this a MinGW-w64 gcc (and not, for instance, the one of Cygwin)?
function Test-MinGwGcc([string]$Gcc) {
    try { return ((& $Gcc -dumpmachine) -match 'mingw') } catch { return $false }
}

# The folder with gcc.exe and mingw32-make.exe, or $null.
function Find-MinGwBin {
    $gcc = Get-Command gcc.exe -ErrorAction SilentlyContinue
    $make = Get-Command mingw32-make.exe -ErrorAction SilentlyContinue
    if ($gcc -and $make -and (Test-MinGwGcc $gcc.Source)) { return (Split-Path $gcc.Source) }
    foreach ($root in @('C:\msys64', (Join-Path $env:SystemDrive 'msys64'))) {
        $bin = Join-Path $root 'mingw64\bin'
        if ((Test-Path (Join-Path $bin 'gcc.exe')) -and (Test-Path (Join-Path $bin 'mingw32-make.exe'))) { return $bin }
    }
    return $null
}

# End the programs of the MSYS2 in $Root.  gpg-agent and dirmngr, which setting
# up the package keys starts, stay around and can make the next step wait for
# ever.  A program that is ended can leave the lock of pacman behind.
function Stop-Msys2([string]$Root) {
    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Remove-Item -Force (Join-Path $Root 'var\lib\pacman\db.lck') -ErrorAction SilentlyContinue
}

# Run one command in the MSYS2 shell.  It is ended when it prints nothing for
# ten minutes, and what it leaves running is ended too.
function Invoke-Msys2([string]$Root, [string]$Label, [int]$From, [int]$To, [string]$Command, [switch]$AllowFail) {
    $end = { Stop-Msys2 $Root }
    Invoke-Step -Label $Label -From $From -To $To -Exe (Join-Path $Root 'usr\bin\bash.exe') -AllowFail:$AllowFail `
        -StallSec 600 -OnStall $end -ArgList @('-lc', "`"$Command`"") | Out-Null
    Stop-Msys2 $Root
}

# MSYS2 with the MinGW-w64 compiler and make.  The bar goes from 4 to 22 percent.
# This follows https://www.msys2.org/docs/ci/ : unpack the archive, do not run
# the MSYS2 installer, which can hang when nobody is there to use it.
function Install-Msys2 {
    $msys = 'C:\msys64'
    $bash = Join-Path $msys 'usr\bin\bash.exe'
    if (-not (Test-Path $bash)) {
        Log 'Downloading MSYS2'
        Set-Stage 5 'Downloading MSYS2'
        $exe = Join-Path ([IO.Path]::GetTempPath()) 'msys2-base-x86_64-latest.sfx.exe'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/msys2/msys2-installer/releases/latest/download/msys2-base-x86_64-latest.sfx.exe' -OutFile $exe
        Invoke-Step -Label 'Unpacking MSYS2' -From 6 -To 8 -Exe $exe -StallSec 600 -ArgList @('-y', '-oC:\') | Out-Null
        Remove-Item -Force $exe -ErrorAction SilentlyContinue
    }
    if (-not (Test-Path $bash)) { throw 'MSYS2 was not installed.  Install it from https://www.msys2.org, then run this script again.' }

    Log 'Installing the MinGW-w64 compiler and make with pacman'
    Stop-Msys2 $msys     # what an earlier run that was given up left behind
    # The first start sets MSYS2 up.
    Invoke-Msys2 $msys 'Setting up MSYS2' 8 10 ' ' -AllowFail
    # The first update may end the shell when it updates the MSYS2 runtime itself.
    Invoke-Msys2 $msys 'Updating MSYS2' 10 14 'pacman -Syu --noconfirm' -AllowFail
    Invoke-Msys2 $msys 'Updating MSYS2' 14 18 'pacman -Syu --noconfirm' -AllowFail
    Invoke-Msys2 $msys 'Installing gcc and make' 18 22 'pacman -S --needed --noconfirm mingw-w64-x86_64-gcc mingw-w64-x86_64-make'
}

function Set-UserEnvironment([string]$InstallDir) {
    $entry = $InstallDir.TrimEnd('\')
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        # Read the value as it is stored, with %VARS% unexpanded, and keep it that way.
        $old = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $parts = @($old -split ';' | Where-Object { $_ -ne '' })
        if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $entry })) {
            $parts += $entry
            $key.SetValue('Path', ($parts -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
        }
    } finally { $key.Close() }
    # This also tells the programs that are running that the environment changed.
    [Environment]::SetEnvironmentVariable('AVIM_HOME', $InstallDir, 'User')
    # And make it work in this window.
    $env:AVIM_HOME = $InstallDir
    if (($env:Path -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $entry) { $env:Path = "$($env:Path);$entry" }
}

try {
    Start-Bar
    Set-Stage 1 'Checking the system'

    # ------------------------------------------------------------ the source
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $Src = Join-Path $RepoRoot 'src'
    if (-not ((Test-Path (Join-Path $Src 'version.c')) -and (Test-Path (Join-Path $Src 'Make_ming.mak')))) {
        throw "$RepoRoot does not look like the aVim source tree"
    }
    $versionH = Get-Content -Raw (Join-Path $Src 'version.h')
    $AvimVersion = if ($versionH -match '#define\s+AVIM_VERSION\s+"([^"]+)"') { $Matches[1] } else { 'unknown' }
    $major = if ($versionH -match '#define\s+VIM_VERSION_MAJOR\s+(\d+)') { $Matches[1] } else { throw 'cannot read the Vim version from version.h' }
    $minor = if ($versionH -match '#define\s+VIM_VERSION_MINOR\s+(\d+)') { $Matches[1] } else { throw 'cannot read the Vim version from version.h' }
    $RuntimeDir = "avim$major$minor"       # the folder next to avim.exe that holds the runtime files

    if (-not [Environment]::Is64BitOperatingSystem) { throw 'aVim is built for 64-bit Windows only' }
    $osName = try { (Get-CimInstance Win32_OperatingSystem).Caption } catch { 'Windows' }
    Log "Detected $osName ($($env:PROCESSOR_ARCHITECTURE))"

    # ------------------------------------------------------------ the prefix
    $Prefix = [IO.Path]::GetFullPath($Prefix).TrimEnd('\')
    if ($Prefix.Length -le 3 -or $Prefix -ieq $env:USERPROFILE.TrimEnd('\')) {
        throw "refusing to use ${Prefix}: choose a folder for aVim only"
    }
    # The folder is removed as a whole when aVim is uninstalled, so only use one
    # that is new, empty or made by this installer.
    if ((Test-Path $Prefix) -and -not (Test-Path (Join-Path $Prefix $Stamp)) -and
        (Get-ChildItem -Force -Path $Prefix | Select-Object -First 1)) {
        throw "$Prefix exists and was not made by the aVim installer; choose another folder with -Prefix"
    }

    # --------------------------------------------------------- dependencies
    Set-Stage 3 'Looking for build tools'
    $MinGwBin = Find-MinGwBin
    if ($MinGwBin) {
        Log "MinGW-w64 found in $MinGwBin"
    } elseif ($NoDeps) {
        throw 'MinGW-w64 gcc and make were not found (installing them was turned off with -NoDeps)'
    } else {
        Install-Msys2
        $MinGwBin = Find-MinGwBin
        if (-not $MinGwBin) { throw 'the MinGW-w64 compiler is still missing after installing MSYS2' }
    }
    $env:Path = "$MinGwBin;$($env:Path)"

    # ------------------------------------------------------ build and install
    Log "Building aVim $AvimVersion in $Src with $Jobs jobs"
    $makeArgs = @('-f', 'Make_ming.mak', 'GUI=no', 'FEATURES=HUGE', 'TERMINAL=yes')
    # Start from a clean state: an earlier build may have used other options.
    Invoke-Step -Label 'Preparing the build' -From 22 -To 24 -Exe 'mingw32-make.exe' -WorkDir $Src -AllowFail -ArgList @('-f', 'Make_ming.mak', 'clean') | Out-Null

    # A dry run tells how many files there are to compile, which the bar follows.
    $total = 0
    try {
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        Push-Location $Src
        try { $dry = & mingw32-make.exe @makeArgs -n 2>$null } finally { Pop-Location; $ErrorActionPreference = $old }
        $total = @($dry | Select-String -SimpleMatch ' -c ').Count
    } catch { $total = 0 }
    if ($total -lt 20) { $total = 0 }

    Invoke-Step -Label 'Compiling' -From 24 -To 90 -Exe 'mingw32-make.exe' -WorkDir $Src -Total $total -ArgList ($makeArgs + @("-j$Jobs")) | Out-Null
    $built = Join-Path $Src 'vim.exe'
    if (-not (Test-Path $built)) { throw "the build finished but $built is missing" }

    Log "Installing in $Prefix"
    Set-Stage 92 "Installing in $Prefix"
    New-Item -ItemType Directory -Force -Path $Prefix | Out-Null
    Set-Content -Path (Join-Path $Prefix $Stamp) -Value "version=$AvimVersion"
    Copy-Item -Force $built (Join-Path $Prefix 'avim.exe')
    foreach ($extra in @('vimrun.exe')) {
        if (Test-Path (Join-Path $Src $extra)) { Copy-Item -Force (Join-Path $Src $extra) $Prefix }
    }
    Set-Stage 94 'Copying the runtime files'
    $rt = Join-Path $Prefix $RuntimeDir
    if (Test-Path $rt) { Remove-Item -Recurse -Force $rt }
    Copy-Item -Recurse (Join-Path $RepoRoot 'runtime') $rt

    # Libraries of the compiler that avim.exe needs, if any.
    $objdump = Join-Path $MinGwBin 'objdump.exe'
    if (Test-Path $objdump) {
        foreach ($line in (& $objdump -p $built | Select-String 'DLL Name:')) {
            $dll = ($line.ToString() -replace '^.*DLL Name:\s*', '').Trim()
            $from = Join-Path $MinGwBin $dll
            if (Test-Path $from) { Copy-Item -Force $from $Prefix }
        }
    }

    # -------------------------------------------------- the environment
    if ($NoPath) {
        Log 'Leaving the environment variables alone (-NoPath)'
    } else {
        Set-Stage 97 'Setting AVIM_HOME and Path'
        Set-UserEnvironment $Prefix
        Log "Set AVIM_HOME and added $Prefix to your user Path"
    }

    Remove-Item -Force $script:BuildLog -ErrorAction SilentlyContinue

    # ----------------------------------------------------------------- done
    Complete-Bar "aVim $AvimVersion is installed"
    Write-Host ''
    & (Join-Path $Prefix 'avim.exe') --version | Select-Object -First 2
    Write-Host ''
    Write-Host "aVim is installed in $Prefix" -ForegroundColor Green
    if ($NoPath) {
        Write-Host "Start it with  $Prefix\avim.exe"
    } else {
        Write-Host 'Open a new terminal and type  avim'
    }
} catch {
    Write-Failure $_.Exception.Message
    exit 1
} finally {
    Restore-Cursor
}
