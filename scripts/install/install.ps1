<#
.SYNOPSIS
    aVim installer for Windows.

.DESCRIPTION
    Builds aVim from the source tree this script is part of and installs it in a
    folder of its own (default: %LOCALAPPDATA%\avim), then puts that folder on
    your user PATH, so that `avim` starts it from any terminal.  A progress bar
    shows how far it is.  It also makes .avimrc in your home folder, the settings
    file of aVim, when there is none; it loads your _vimrc if you have one.

    Nothing has to be installed beforehand: when no MinGW-w64 compiler is found,
    w64devkit (MinGW-w64 gcc and make in one archive) is downloaded and unpacked
    in %LOCALAPPDATA%\avim-tools.  It is kept there for later updates and removed
    together with aVim.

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
    Do not download the compiler when it is missing.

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
# The compiler that is downloaded when there is none.  The hash is the one that
# GitHub shows for this file of the release, change the two together.
$DevKitVersion = '2.12.1'
$DevKitSha256 = '4b83a2d99084cd47a63d7845cfcf6cb21423a2b941ef59f7b17d152d82e3333a'
$ToolsDir = Join-Path $env:LOCALAPPDATA 'avim-tools'
$DevKit = Join-Path $ToolsDir "w64devkit-$DevKitVersion"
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
    $bins = @('C:\msys64\mingw64\bin', (Join-Path $env:SystemDrive 'msys64\mingw64\bin'), (Join-Path $DevKit 'bin'))
    foreach ($bin in $bins) {
        if ((Test-Path (Join-Path $bin 'gcc.exe')) -and (Test-Path (Join-Path $bin 'mingw32-make.exe'))) { return $bin }
    }
    return $null
}

# Download w64devkit and unpack it.  The bar goes from 4 to 22 percent.  It is
# unpacked beside its folder and then renamed, so that a run that was given up
# does not leave half a compiler behind.
function Install-DevKit {
    Log "Downloading the compiler (w64devkit $DevKitVersion)"
    $exe = Join-Path ([IO.Path]::GetTempPath()) "w64devkit-x64-$DevKitVersion.7z.exe"
    $part = Join-Path $ToolsDir 'unpacking'
    try {
        Save-Download "https://github.com/skeeto/w64devkit/releases/download/v$DevKitVersion/w64devkit-x64-$DevKitVersion.7z.exe" $exe 'Downloading the compiler' 4 16
        if ((Get-FileHash -Algorithm SHA256 $exe).Hash -ne $DevKitSha256) {
            throw 'the downloaded compiler is not the expected file, run this script again'
        }
        if (Test-Path $part) { Remove-Item -Recurse -Force $part }
        New-Item -ItemType Directory -Force -Path $part | Out-Null
        Invoke-Step -Label 'Unpacking the compiler' -From 16 -To 22 -Exe $exe -ArgList @('-y', "`"-o$part`"") | Out-Null
        if (Test-Path $DevKit) { Remove-Item -Recurse -Force $DevKit }
        Move-Item (Join-Path $part 'w64devkit') $DevKit
    } finally {
        Remove-Item -Recurse -Force $exe, $part -ErrorAction SilentlyContinue
    }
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
        Install-DevKit
        $MinGwBin = Find-MinGwBin
        if (-not $MinGwBin) { throw "the compiler that was downloaded does not work: remove $DevKit and run this script again" }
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

    # ------------------------------------------------ the settings file
    Set-Stage 98 'Setting up .avimrc'
    Install-Avimrc (Join-Path $RepoRoot 'runtime\avimrc_template.vim') $Prefix

    Remove-Item -Force $script:BuildLog -ErrorAction SilentlyContinue

    # ----------------------------------------------------------------- done
    Complete-Bar "aVim $AvimVersion is installed"
    Write-Host ''
    & (Join-Path $Prefix 'avim.exe') --version | Select-Object -First 2
    Write-Host ''
    Write-Host "aVim is installed in $Prefix" -ForegroundColor Green
    if (Test-Path -LiteralPath $script:Avimrc) { Write-Host "Your settings are in $($script:Avimrc)" }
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
