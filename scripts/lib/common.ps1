# Shared by install.ps1 and uninstall.ps1: messages and a progress bar.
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

# The size of a file that another process is writing to.  The size in the
# folder can be out of date until the file is closed, thus open it.
function Get-FileLength([string]$Path) {
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try { return $fs.Length } finally { $fs.Dispose() }
    } catch { return 0L }
}

# Run a program with its output in the build log and move the bar from $From to
# $To percent meanwhile.  With $Total the bar follows the number of output lines
# that contain $Pattern (one per compiled file); otherwise it creeps forward.
# Returns the exit code.  A failure stops the script, unless $AllowFail is set.
# With $StallSec the program gets an empty standard input, so that a question
# cannot wait for an answer, and is ended when it printed nothing for that many
# seconds.  That counts as a failure; $OnStall then ends what it left running.
# (Start-Process keeps stderr from turning into errors in Windows PowerShell.)
function Invoke-Step {
    param(
        [string]$Label, [int]$From, [int]$To, [string]$Exe, [string[]]$ArgList = @(),
        [string]$WorkDir = (Get-Location).Path, [string]$Note = '',
        [int]$Total = 0, [string]$Pattern = ' -c ', [switch]$AllowFail,
        [int]$StallSec = 0, [scriptblock]$OnStall
    )
    $out = [IO.Path]::GetTempFileName()
    $err = [IO.Path]::GetTempFileName()
    $t0 = Get-Date
    $sp = @{ FilePath = $Exe; WorkingDirectory = $WorkDir; NoNewWindow = $true; PassThru = $true; RedirectStandardOutput = $out; RedirectStandardError = $err }
    if ($ArgList.Count -gt 0) { $sp.ArgumentList = $ArgList }
    $in = $null
    if ($StallSec -gt 0) {
        $in = [IO.Path]::GetTempFileName()
        $sp.RedirectStandardInput = $in
    }
    $p = Start-Process @sp
    $null = $p.Handle      # without this the exit code can be lost
    $seen = 0L
    $lastOutput = Get-Date
    $stalled = $false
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
            if ($StallSec -gt 0) {
                $size = (Get-FileLength $out) + (Get-FileLength $err)
                if ($size -ne $seen) {
                    $seen = $size
                    $lastOutput = Get-Date
                } elseif (((Get-Date) - $lastOutput).TotalSeconds -ge $StallSec) {
                    $stalled = $true
                    break
                }
            }
            Start-Sleep -Milliseconds 250
        }
        if ($stalled) {
            Warn "$Label printed nothing for $StallSec seconds, ending it"
            try { $p.Kill() } catch { }
            if ($OnStall) { & $OnStall }
        }
        $p.WaitForExit()
    } finally {
        if (-not $p.HasExited) { try { $p.Kill() } catch { } }
    }
    $code = if ($stalled) { -1 } else { $p.ExitCode }
    Add-Content -Path $script:BuildLog -Value (Get-Content -Path $out, $err -ErrorAction SilentlyContinue)
    Remove-Item -Force $out, $err -ErrorAction SilentlyContinue
    if ($in) { Remove-Item -Force $in -ErrorAction SilentlyContinue }
    if (($code -ne 0) -and (-not $AllowFail)) {
        Clear-Bar
        Get-Content -Path $script:BuildLog -Tail 40 | Write-Host
        throw "$Label failed.  The whole output is in $($script:BuildLog)"
    }
    Set-Stage $To $Label
    return $code
}
