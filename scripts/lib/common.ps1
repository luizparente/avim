# Shared by install.ps1 and uninstall.ps1: messages, a progress bar and the
# settings file .avimrc.
# Dot-source it, do not run it.  It expects the caller to set
# $script:BuildLog to the path of a log file for the output of build steps.

$script:Tty = $false
try { $script:Tty = ((-not [Console]::IsOutputRedirected) -and ($Host.Name -eq 'ConsoleHost')) } catch { }

$script:BarActive = $false
$script:BarPct = 0
$script:BarLabel = ''
$script:BarDetail = ''
$script:BarT0 = Get-Date
$script:SpinI = 0
# Block characters, from their code points so that this file stays plain ASCII.
$script:BarFull = [string][char]0x2588
$script:BarEmpty = [string][char]0x2591
$script:BarDone = [string][char]0x221A
if ($env:AVIM_ASCII) { $script:BarFull = '#'; $script:BarEmpty = '-'; $script:BarDone = 'v' }

function Get-Cols {
    try { $w = $Host.UI.RawUI.WindowSize.Width; if ($w -ge 40) { return $w } } catch { }
    return 80
}

# Draw the bar on the last line:  [######------]  42% | Compiling  86/190 files  0:21
function Show-Bar([int]$Pct, [string]$Label, [string]$Detail = '') {
    $script:BarPct = $Pct; $script:BarLabel = $Label; $script:BarDetail = $Detail; $script:BarActive = $true
    if (-not $script:Tty) { return }
    $cols = Get-Cols
    $w = [Math]::Max(10, [Math]::Min(36, $cols - 34))
    $filled = [int][Math]::Floor($Pct * $w / 100)
    $script:SpinI = ($script:SpinI + 1) % 4
    $spin = if ($Pct -ge 100) { $script:BarDone } else { '|/-\'[$script:SpinI] }
    $elapsed = (Get-Date) - $script:BarT0
    $time = '{0}:{1:00}' -f [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
    $text = $Label
    if ($Detail) { $text = "$text  $Detail" }
    $room = [Math]::Max(8, $cols - $w - 20)
    if ($text.Length -gt $room) { $text = $text.Substring(0, $room) }
    $rest = ('] {0,3}% {1} {2} {3}' -f $Pct, $spin, $text, $time).PadRight($cols - $w - 3)
    Write-Host -NoNewline "`r["
    Write-Host -NoNewline ($script:BarFull * $filled) -ForegroundColor Green
    Write-Host -NoNewline ($script:BarEmpty * ($w - $filled)) -ForegroundColor DarkGray
    Write-Host -NoNewline $rest
}

function Clear-Bar {
    if ($script:Tty -and $script:BarActive) { Write-Host -NoNewline ("`r" + (' ' * ((Get-Cols) - 1)) + "`r") }
}

function Restore-Bar {
    if ($script:Tty -and $script:BarActive) { Show-Bar $script:BarPct $script:BarLabel $script:BarDetail }
}

# Messages go above the bar.
function Log([string]$Message)  { Clear-Bar; Write-Host "==> $Message" -ForegroundColor Green; Restore-Bar }
function Warn([string]$Message) { Clear-Bar; Write-Host "warning: $Message" -ForegroundColor Yellow; Restore-Bar }

# Show a stage of the work.  Without a console this prints one line per stage.
function Set-Stage([int]$Pct, [string]$Label) {
    if ($script:Tty) {
        Show-Bar $Pct $Label
    } else {
        $script:BarPct = $Pct; $script:BarLabel = $Label
        Write-Host ('[{0,3}%] {1}' -f $Pct, $Label)
    }
}

function Start-Bar {
    $script:BarT0 = Get-Date
    try { [Console]::CursorVisible = $false } catch { }
}

function Restore-Cursor {
    try { [Console]::CursorVisible = $true } catch { }
}

function Complete-Bar([string]$Label) {
    if ($script:Tty) { Show-Bar 100 $Label; Write-Host '' } else { Write-Host "[100%] $Label" }
    $script:BarActive = $false
    Restore-Cursor
}

# Print the error of a failed run, below the bar.
function Write-Failure([string]$Message) {
    Clear-Bar
    $script:BarActive = $false
    Restore-Cursor
    Write-Host "error: $Message" -ForegroundColor Red
}

# Number of times Pattern occurs in a file that another process is writing to.
function Get-MatchCount([string]$Path, [string]$Pattern) {
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try { $text = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
        return ([regex]::Matches($text, [regex]::Escape($Pattern))).Count
    } catch { return 0 }
}

# Download a file and move the bar from $From to $To percent meanwhile.  It fails
# when nothing arrives for a minute.
function Save-Download([string]$Url, [string]$Path, [string]$Label, [int]$From, [int]$To) {
    Set-Stage $From $Label
    $req = [Net.WebRequest]::Create($Url)
    $req.Timeout = 60000
    $req.ReadWriteTimeout = 60000
    $res = $req.GetResponse()
    try {
        $total = $res.ContentLength
        $in = $res.GetResponseStream()
        $out = [IO.File]::Create($Path)
        try {
            $buf = New-Object byte[] 65536
            $got = 0L
            $last = [DateTime]::MinValue
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                $got += $n
                if ($script:Tty -and (([DateTime]::Now - $last).TotalMilliseconds -ge 100)) {
                    $last = [DateTime]::Now
                    $pct = if ($total -gt 0) { $From + [int](($To - $From) * $got / $total) } else { $From }
                    Show-Bar $pct $Label ('{0:N1} MB' -f ($got / 1MB))
                }
            }
        } finally { $out.Dispose(); $in.Dispose() }
    } finally { $res.Close() }
    Set-Stage $To $Label
}

# Run a program with its output in the build log and move the bar from $From to
# $To percent meanwhile.  With $Total the bar follows the number of output lines
# that contain $Pattern (one per compiled file); otherwise it creeps forward.
# Returns the exit code.  A failure stops the script, unless $AllowFail is set.
# (Start-Process keeps stderr from turning into errors in Windows PowerShell.)
function Invoke-Step {
    param(
        [string]$Label, [int]$From, [int]$To, [string]$Exe, [string[]]$ArgList = @(),
        [string]$WorkDir = (Get-Location).Path, [string]$Note = '',
        [int]$Total = 0, [string]$Pattern = ' -c ', [switch]$AllowFail
    )
    $out = [IO.Path]::GetTempFileName()
    $err = [IO.Path]::GetTempFileName()
    $t0 = Get-Date
    $sp = @{ FilePath = $Exe; WorkingDirectory = $WorkDir; NoNewWindow = $true; PassThru = $true; RedirectStandardOutput = $out; RedirectStandardError = $err }
    if ($ArgList.Count -gt 0) { $sp.ArgumentList = $ArgList }
    $p = Start-Process @sp
    $null = $p.Handle      # without this the exit code can be lost
    try {
        while (-not $p.HasExited) {
            $detail = $Note
            if ($Total -gt 0) {
                $n = [Math]::Min($Total, (Get-MatchCount $out $Pattern))
                $pct = $From + [int](($To - $From) * $n / $Total)
                $detail = "$n/$Total files"
                if ($Note) { $detail = "$detail  $Note" }
            } else {
                $e = ((Get-Date) - $t0).TotalSeconds
                $pct = $From + [int](($To - $From) * $e / ($e + 25))
            }
            if ($script:Tty) { Show-Bar $pct $Label $detail }
            Start-Sleep -Milliseconds 250
        }
        $p.WaitForExit()
    } finally {
        if (-not $p.HasExited) { try { $p.Kill() } catch { } }
    }
    $code = $p.ExitCode
    Add-Content -Path $script:BuildLog -Value (Get-Content -Path $out, $err -ErrorAction SilentlyContinue)
    Remove-Item -Force $out, $err -ErrorAction SilentlyContinue
    if (($code -ne 0) -and (-not $AllowFail)) {
        Clear-Bar
        Get-Content -Path $script:BuildLog -Tail 40 | Write-Host
        throw "$Label failed.  The whole output is in $($script:BuildLog)"
    }
    Set-Stage $To $Label
    return $code
}

# The folder that aVim uses for $HOME and "~", see init_homedir() in misc1.c.
function Get-VimHome {
    $dir = $env:HOME
    if (-not $dir -and $env:HOMEDRIVE) { $dir = $env:HOMEDRIVE + $(if ($env:HOMEPATH) { $env:HOMEPATH } else { '\' }) }
    if (-not $dir) { $dir = $env:USERPROFILE }
    # $HOME can be the text "%USERPROFILE%".
    return [Environment]::ExpandEnvironmentVariables($dir)
}

# The part of .avimrc that depends on what is there.  While .avimrc exists aVim
# does not read a vimrc, so load the one that aVim has used until now.  Without
# one aVim used the defaults of Vim.
function Get-AvimrcBase([string]$VimHome, [string]$VimDir) {
    # In the order in which aVim looks for them.
    foreach ($name in @('~/_vimrc', '~/.vimrc', '~/vimfiles/vimrc', '$VIM/_vimrc', '$VIM/.vimrc',
                        '~/_exrc', '~/.exrc', '$VIM/_exrc', '$VIM/.exrc')) {
        $dir, $rest = $name -split '/', 2
        $base = if ($dir -eq '~') { $VimHome } else { $VimDir }
        if (Test-Path -LiteralPath (Join-Path $base $rest) -PathType Leaf) {
            return @('" Your settings for Vim.  Remove these lines to not use them in aVim.',
                     "if filereadable(expand('$name'))", "  source $name", 'endif')
        }
    }
    return @('" The defaults of Vim: syntax highlighting, file types and more.', 'source $VIMRUNTIME/defaults.vim')
}

# Make .avimrc, the settings file of aVim.  One that is there is never changed.
# Sets $script:Avimrc to its name.
function Install-Avimrc([string]$Template, [string]$InstallDir) {
    $vimHome = Get-VimHome
    $script:Avimrc = $rc = Join-Path $vimHome '.avimrc'
    foreach ($name in @('.avimrc', '_avimrc')) {
        $file = Join-Path $vimHome $name
        if (Test-Path -LiteralPath $file) { $script:Avimrc = $rc = $file; Log "Keeping your settings in $rc"; break }
    }
    if (-not (Test-Path -LiteralPath $rc)) {
        $vimDir = if ($env:VIM) { $env:VIM } else { $InstallDir }
        $lines = foreach ($line in (Get-Content -LiteralPath $Template)) {
            if ($line -eq '@BASE@') { Get-AvimrcBase $vimHome $vimDir } else { $line }
        }
        try {
            [IO.File]::WriteAllText($rc, (($lines -join "`r`n") + "`r`n"))
            Log "Wrote $rc, the settings of aVim"
        } catch {
            Warn "could not write ${rc}: aVim uses _vimrc or the defaults of Vim until you make it"
            return
        }
    }
    if ($env:AVIMINIT -or $env:VIMINIT) { Warn "AVIMINIT or VIMINIT is set: aVim uses that instead of $rc" }
}
