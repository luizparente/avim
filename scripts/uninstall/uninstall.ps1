<#
.SYNOPSIS
    aVim uninstaller for Windows.

.DESCRIPTION
    Removes what scripts\install\install.ps1 (or quick_install.ps1) set up: the
    install folder (default: %LOCALAPPDATA%\avim), the AVIM_HOME variable, the
    install folder in your user Path and the compiler that was downloaded to
    %LOCALAPPDATA%\avim-tools.

    It does not remove an MSYS2 or another compiler that you have, and it leaves
    your own files alone (.avimrc, _vimrc, vimfiles and the like).

    Close every aVim window first: a program that is running cannot be deleted.

    Run it with:
      powershell -ExecutionPolicy Bypass -File scripts\uninstall\uninstall.ps1

.PARAMETER Prefix
    The install folder.  Default: the AVIM_HOME variable, else %LOCALAPPDATA%\avim.

.PARAMETER Yes
    Do not ask for confirmation.
#>
param(
    [string]$Prefix = '',
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$Stamp = '.avim-install'
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

try {
    if (-not $Prefix) { $Prefix = [Environment]::GetEnvironmentVariable('AVIM_HOME', 'User') }
    if (-not $Prefix) { $Prefix = Join-Path $env:LOCALAPPDATA 'avim' }
    $Prefix = [IO.Path]::GetFullPath($Prefix).TrimEnd('\')
    $entry = $Prefix
    $tools = Join-Path $env:LOCALAPPDATA 'avim-tools'
    $foundTools = Test-Path $tools

    $foundDir = $false
    if (Test-Path (Join-Path $Prefix $Stamp)) {
        if ($Prefix.Length -le 3 -or $Prefix -ieq $env:USERPROFILE.TrimEnd('\')) { throw "refusing to remove $Prefix" }
        $foundDir = $true
    } elseif (Test-Path $Prefix) {
        Warn "$Prefix was not made by the aVim installer, leaving it alone"
    }

    # The Path entry is the install folder, as the installer wrote it.
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $old = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $parts = @($old -split ';' | Where-Object { $_ -ne '' })
        $kept = @($parts | Where-Object { $_.TrimEnd('\') -ine $entry })
        $foundPath = ($kept.Count -ne $parts.Count)
        $foundHome = $null -ne $key.GetValue('AVIM_HOME', $null)

        if (-not ($foundDir -or $foundPath -or $foundHome -or $foundTools)) {
            Log "aVim is not installed (nothing in $Prefix or in the user environment)"
            return
        }

        Write-Host 'This will remove:'
        if ($foundDir)  { Write-Host "  $Prefix" }
        if ($foundTools) { Write-Host "  $tools (the compiler)" }
        if ($foundPath) { Write-Host "  $entry from your user Path" }
        if ($foundHome) { Write-Host '  the AVIM_HOME variable' }
        if (-not $Yes) {
            $answer = Read-Host 'Continue? [y/N]'
            if ($answer -notmatch '^(y|yes)$') { throw 'cancelled' }
        }

        Start-Bar
        Set-Stage 5 'Removing aVim'

        if ($foundPath) {
            $key.SetValue('Path', ($kept -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
            Log 'Removed aVim from your user Path'
            Set-Stage 15 'Cleaned the user Path'
        }
    } finally { $key.Close() }

    # Removing the variable through the API also tells the running programs.
    [Environment]::SetEnvironmentVariable('AVIM_HOME', $null, 'User')
    Remove-Item Env:\AVIM_HOME -ErrorAction SilentlyContinue
    $env:Path = (($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ine $entry }) -join ';'
    Set-Stage 25 'Removed AVIM_HOME'

    if ($foundDir) {
        # One item at a time, so that the bar can follow.
        $items = @(Get-ChildItem -Force -Path $Prefix)
        $n = 0
        try {
            foreach ($item in $items) {
                Remove-Item -Recurse -Force $item.FullName
                $n++
                if ($script:Tty) { Show-Bar (25 + [int](70 * $n / ($items.Count + 1))) "Removing $Prefix" "$n/$($items.Count)" }
            }
            Remove-Item -Recurse -Force $Prefix
        } catch {
            throw "could not remove $Prefix ($($_.Exception.Message)).  Close every aVim window and run this script again."
        }
        Log "Removed $Prefix"
    }

    if ($foundTools) {
        Set-Stage 96 'Removing the compiler'
        Remove-Item -Recurse -Force $tools
        Log "Removed $tools"
    }

    Complete-Bar 'aVim is uninstalled'
    Write-Host ''
    Write-Host 'Terminals that are open keep the old Path until you close them.'
    $rc = Join-Path (Get-VimHome) '.avimrc'
    if (Test-Path -LiteralPath $rc) { Write-Host "Your settings in $rc are still there." }
} catch {
    Write-Failure $_.Exception.Message
    exit 1
} finally {
    Restore-Cursor
}
