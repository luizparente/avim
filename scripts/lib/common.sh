# shellcheck shell=bash
#
# Shared by scripts/install/install.sh and scripts/uninstall/uninstall.sh:
# messages, a progress bar, detection of the operating system, and ~/.avimrc.
# Source it, do not run it.  Works with the bash 3.2 that macOS ships.

# ------------------------------------------------------------------ output

TTY=0
if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; then TTY=1; fi

B=''; G=''; Y=''; R=''; D=''; N=''
if [ "$TTY" -eq 1 ] && [ -z "${NO_COLOR:-}" ]; then
    B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; D=$'\033[2m'; N=$'\033[0m'
fi

# Block characters in a UTF-8 terminal, plain ones anywhere else.
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) BAR_FULL='█'; BAR_EMPTY='░'; SPIN_SET=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏'); BAR_DONE='✔' ;;
    *)                                  BAR_FULL='#'; BAR_EMPTY='-'; SPIN_SET=('|' '/' '-' '\'); BAR_DONE='v' ;;
esac

BAR_ACTIVE=0
BAR_PCT=0
BAR_LABEL=''
BAR_DETAIL=''
BAR_T0=$SECONDS
SPIN_I=0
SPIN_N=${#SPIN_SET[@]}
CHILD_PID=''

# Draw the bar on the last line:  [██████░░░░░░]  42% ⠹ Compiling  86/190 files  0:21
bar_draw() {
    local pct="$1" label="$2" detail="${3:-}" cols w filled i full='' empty='' text room t line spin
    BAR_PCT=$pct; BAR_LABEL=$label; BAR_DETAIL=$detail; BAR_ACTIVE=1
    [ "$TTY" -eq 1 ] || return 0
    cols="$(tput cols 2>/dev/null || echo 80)"
    w=$(( cols - 34 )); [ "$w" -gt 36 ] && w=36; [ "$w" -lt 10 ] && w=10
    filled=$(( pct * w / 100 ))
    i=0
    while [ "$i" -lt "$filled" ]; do full="$full$BAR_FULL"; i=$((i + 1)); done
    while [ "$i" -lt "$w" ]; do empty="$empty$BAR_EMPTY"; i=$((i + 1)); done
    SPIN_I=$(( (SPIN_I + 1) % SPIN_N ))
    text="$label"
    [ -z "$detail" ] || text="$text  $detail"
    room=$(( cols - w - 20 )); [ "$room" -lt 8 ] && room=8
    text="${text:0:$room}"
    t=$(( SECONDS - BAR_T0 ))
    spin="${SPIN_SET[$SPIN_I]}"
    if [ "$pct" -ge 100 ]; then spin="$BAR_DONE"; fi
    line="${G}[${full}${D}${empty}${N}${G}]${N} $(printf '%3d%%' "$pct") ${G}${spin}${N} ${text} ${D}$(printf '%d:%02d' $((t / 60)) $((t % 60)))${N}"
    printf '\r\033[K%s' "$line"
}

bar_clear() {
    if [ "$TTY" -eq 1 ] && [ "$BAR_ACTIVE" -eq 1 ]; then printf '\r\033[K'; fi
    return 0
}

bar_redraw() {
    if [ "$TTY" -eq 1 ] && [ "$BAR_ACTIVE" -eq 1 ]; then bar_draw "$BAR_PCT" "$BAR_LABEL" "$BAR_DETAIL"; fi
    return 0
}

# Show a stage of the work.  Without a terminal this prints one line per stage.
bar_set() {
    if [ "$TTY" -eq 1 ]; then
        bar_draw "$1" "$2"
    else
        BAR_PCT=$1; BAR_LABEL=$2
        printf '[%3d%%] %s\n' "$1" "$2"
    fi
}

bar_start() {
    BAR_T0=$SECONDS
    if [ "$TTY" -eq 1 ]; then printf '\033[?25l'; fi
}

bar_finish() {
    if [ "$TTY" -eq 1 ]; then
        BAR_PCT=100; BAR_LABEL="$1"; BAR_DETAIL=''
        SPIN_I=$(( SPIN_N - 1 ))
        bar_draw 100 "$1"
        printf '\n'
    else
        printf '[100%%] %s\n' "$1"
    fi
    BAR_ACTIVE=0
}

# Messages go above the bar.
log()  { bar_clear; printf '%s==>%s %s\n' "$G$B" "$N" "$*"; bar_redraw; }
warn() { bar_clear; printf '%swarning:%s %s\n' "$Y$B" "$N" "$*" >&2; bar_redraw; }
die()  { bar_clear; printf '%serror:%s %s\n' "$R$B" "$N" "$*" >&2; BAR_ACTIVE=0; exit 1; }

ui_cleanup() {
    if [ -n "$CHILD_PID" ] && kill -0 "$CHILD_PID" 2>/dev/null; then kill "$CHILD_PID" 2>/dev/null || true; fi
    if [ "$TTY" -eq 1 ]; then printf '\033[?25h'; fi
}
trap ui_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# run_step LABEL FROM TO COMMAND...
# Runs the command with its output in $LOG, moves the bar from FROM to TO
# percent meanwhile.  When PROG_TOTAL and PROG_PATTERN are set the bar follows
# the number of output lines that contain the pattern (one per compiled file);
# otherwise it creeps forward.  STEP_NOTE is shown after the label.
run_step() {
    local label="$1" from="$2" to="$3" out pid rc n pct e t0 detail
    shift 3
    out="$(mktemp "${TMPDIR:-/tmp}/avim-step.XXXXXX")"
    t0=$SECONDS
    "$@" > "$out" 2>&1 &
    pid=$!
    CHILD_PID=$pid
    while kill -0 "$pid" 2>/dev/null; do
        detail="${STEP_NOTE:-}"
        e=$(( SECONDS - t0 ))
        if [ -n "${PROG_TOTAL:-}" ] && [ "${PROG_TOTAL:-0}" -gt 0 ]; then
            n="$(grep -c -- "$PROG_PATTERN" "$out" 2>/dev/null || true)"
            [ "${n:-0}" -le "$PROG_TOTAL" ] || n=$PROG_TOTAL
            pct=$(( from + (to - from) * ${n:-0} / PROG_TOTAL ))
            detail="${n:-0}/$PROG_TOTAL files${detail:+  $detail}"
        else
            pct=$(( from + (to - from) * e / (e + 25) ))
        fi
        if [ "$TTY" -eq 1 ]; then bar_draw "$pct" "$label" "$detail"; fi
        sleep 0.2
    done
    wait "$pid" && rc=0 || rc=$?
    CHILD_PID=''
    cat "$out" >> "$LOG"
    rm -f "$out"
    PROG_TOTAL=''; PROG_PATTERN=''; STEP_NOTE=''
    if [ "$rc" -ne 0 ]; then
        bar_clear; BAR_ACTIVE=0
        tail -n 40 "$LOG" >&2
        die "$label failed.  The whole output is in $LOG"
    fi
    if [ "$TTY" -eq 1 ]; then bar_draw "$to" "$label"; else printf '[%3d%%] %s\n' "$to" "$label"; fi
}

# ------------------------------------------------------ operating system

# Sets PLATFORM (linux, macos, windows or unsupported), OS_NAME, ARCH, WSL and,
# on Linux, PKG_MGR.
detect_platform() {
    local kernel pm
    kernel="$(uname -s 2>/dev/null || echo unknown)"
    ARCH="$(uname -m 2>/dev/null || echo unknown)"
    WSL=0; PKG_MGR=''; OS_NAME="$kernel"
    case "$kernel" in
        Linux)
            PLATFORM=linux
            if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2>/dev/null; then WSL=1; fi
            if [ -r /etc/os-release ]; then
                OS_NAME="$(. /etc/os-release; echo "${PRETTY_NAME:-${NAME:-Linux}}")"
            else
                OS_NAME=Linux
            fi
            for pm in apt-get dnf yum pacman zypper apk xbps-install; do
                if command -v "$pm" >/dev/null 2>&1; then PKG_MGR="$pm"; break; fi
            done
            ;;
        Darwin)
            PLATFORM=macos
            OS_NAME="macOS $(sw_vers -productVersion 2>/dev/null || true)"
            ;;
        MINGW*|MSYS*|CYGWIN*)
            PLATFORM=windows
            OS_NAME="Windows (from a $kernel shell)"
            ;;
        *)
            PLATFORM=unsupported
            ;;
    esac
}

# Hand the work to a PowerShell script, for Git Bash, MSYS2 and Cygwin on Windows.
# delegate_to_powershell SCRIPT.ps1 ARGS...   (paths in ARGS must be Windows paths)
delegate_to_powershell() {
    local ps1="$1" ps win
    shift
    ps="$(command -v powershell.exe || command -v pwsh.exe || true)"
    [ -n "$ps" ] || die "PowerShell was not found.  Run the .ps1 script from PowerShell instead."
    command -v cygpath >/dev/null 2>&1 || die "cygpath was not found, cannot hand over to PowerShell"
    win="$(cygpath -w "$ps1")"
    exec "$ps" -NoProfile -ExecutionPolicy Bypass -File "$win" "$@"
}

describe_platform() {
    log "Detected $OS_NAME ($ARCH)"
    if [ "$WSL" -eq 1 ]; then
        warn "this is WSL: aVim is built for Linux inside it.  For the Windows version run install.ps1 from PowerShell"
    fi
}

# The part of ~/.avimrc that depends on what is there.  While ~/.avimrc exists
# aVim does not read a vimrc, so load the one that aVim has used until now.
# Without one aVim used the defaults of Vim.
avimrc_base() {
    local xdg='~/.config/vim/vimrc' xdg_file="$HOME/.config/vim/vimrc" name file
    if [ -n "${XDG_CONFIG_HOME:-}" ]; then
        xdg='$XDG_CONFIG_HOME/vim/vimrc'
        xdg_file="$XDG_CONFIG_HOME/vim/vimrc"
    fi
    # In the order in which aVim looks for them.
    for name in '~/.vimrc' '~/_vimrc' '~/.vim/vimrc' "$xdg" '~/.exrc' '~/_exrc'; do
        case "$name" in
            '~/'*) file="$HOME/${name#??}" ;;
            *)     file="$xdg_file" ;;
        esac
        if [ -f "$file" ] && [ -r "$file" ]; then
            printf '" Your settings for Vim.  Remove these lines to not use them in aVim.\n'
            printf "if filereadable(expand('%s'))\n  source %s\nendif\n" "$name" "$name"
            return 0
        fi
    done
    printf '" The defaults of Vim: syntax highlighting, file types and more.\n'
    printf 'source $VIMRUNTIME/defaults.vim\n'
}

# setup_avimrc TEMPLATE: make ~/.avimrc, the settings file of aVim.  One that is
# there is never changed, also not when it is a symlink to nowhere.  Sets AVIMRC
# to its name.
setup_avimrc() {
    local template="$1" line text=''
    AVIMRC="$HOME/.avimrc"
    # Like .vimrc, the name can start with "_".
    if [ ! -e "$AVIMRC" ] && [ ! -L "$AVIMRC" ] && [ -e "$HOME/_avimrc" ]; then
        AVIMRC="$HOME/_avimrc"
    fi
    if [ -e "$AVIMRC" ] || [ -L "$AVIMRC" ]; then
        log "Keeping your settings in $AVIMRC"
    else
        while IFS= read -r line || [ -n "$line" ]; do
            if [ "$line" = '@BASE@' ]; then line="$(avimrc_base)"; fi
            text="$text$line"$'\n'
        done < "$template"
        if (printf '%s' "$text" > "$AVIMRC") 2>/dev/null; then
            log "Wrote $AVIMRC, the settings of aVim"
        else
            warn "could not write $AVIMRC: aVim uses ~/.vimrc or the defaults of Vim until you make it"
            return 0
        fi
    fi
    if [ -n "${AVIMINIT:-}${VIMINIT:-}" ]; then
        warn "\$AVIMINIT or \$VIMINIT is set: aVim uses that instead of $AVIMRC"
    fi
}
