#!/usr/bin/env bash
#
# aVim installer for Linux, macOS and Windows shells (Git Bash, MSYS2, Cygwin).
#
# Builds aVim from the source tree this script is part of and installs it in a
# directory of its own (default: ~/.avim), then puts that directory on the PATH
# of your shell, so that `avim` starts it from any terminal.  A progress bar
# shows how far it is.  It also makes ~/.avimrc, the settings file of aVim, when
# there is none; it loads your ~/.vimrc if you have one.
#
# The script finds out which system it runs on and adapts:
#   Linux    installs the build tools with the package manager it finds (apt,
#            dnf, yum, pacman, zypper, apk or xbps).  This asks for sudo.
#   macOS    installs the Command Line Tools (not the full Xcode) when there is
#            no compiler yet.
#   Windows  hands over to install.ps1 (Git Bash, MSYS2, Cygwin).
# Nothing has to be installed beforehand.  The build tools stay installed when
# aVim is removed.
#
# Usage: scripts/install/install.sh [options]
#
#   --prefix DIR   install in DIR, which must be used for aVim only
#                  (default: $AVIM_PREFIX or ~/.avim)
#   --no-deps      do not install missing build tools
#   --no-path      do not change the startup files of your shell
#   --jobs N       number of compiler jobs (default: number of CPUs)
#   -h, --help     show this text
#
# Environment variables set in your shell startup files:
#   AVIM_HOME      the install directory
#   PATH           gets $AVIM_HOME/bin added to the end
#
# Remove it again with scripts/uninstall/uninstall.sh.

set -euo pipefail

PREFIX="${AVIM_PREFIX:-$HOME/.avim}"
INSTALL_DEPS=1
SET_PATH=1
JOBS=""
PREFIX_GIVEN=0
ARGS_FOR_PS=()

MARK_BEGIN='# >>> avim >>>'
MARK_END='# <<< avim <<<'
FISH_MARK='# aVim installer'
STAMP='.avim-install'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)  [ $# -ge 2 ] || die "--prefix needs a directory"; PREFIX="$2"; PREFIX_GIVEN=1; shift 2 ;;
        --prefix=*) PREFIX="${1#--prefix=}"; PREFIX_GIVEN=1; shift ;;
        --no-deps) INSTALL_DEPS=0; shift ;;
        --no-path) SET_PATH=0; shift ;;
        --jobs)    [ $# -ge 2 ] || die "--jobs needs a number"; JOBS="$2"; shift 2 ;;
        --jobs=*)  JOBS="${1#--jobs=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

# ------------------------------------------------- which system is this?

detect_platform
case "$PLATFORM" in
    linux|macos) ;;
    windows)
        # Git Bash, MSYS2 or Cygwin: the Windows build is made by install.ps1.
        ps_args=()
        [ "$PREFIX_GIVEN" -eq 0 ] || ps_args+=(-Prefix "$(cygpath -w "$PREFIX")")
        [ "$INSTALL_DEPS" -eq 1 ] || ps_args+=(-NoDeps)
        [ "$SET_PATH" -eq 1 ] || ps_args+=(-NoPath)
        [ -z "$JOBS" ] || ps_args+=(-Jobs "$JOBS")
        printf 'Detected %s: handing over to install.ps1\n' "$OS_NAME"
        delegate_to_powershell "$SCRIPT_DIR/install.ps1" ${ps_args[@]+"${ps_args[@]}"}
        ;;
    *) die "$OS_NAME is not supported.  aVim can be built on Linux, macOS and Windows" ;;
esac

# ---------------------------------------------------------------- the source

[ -f "$REPO_ROOT/src/version.c" ] && [ -f "$REPO_ROOT/src/configure" ] ||
    die "$REPO_ROOT does not look like the aVim source tree"

AVIM_VERSION="$(sed -n 's/^#define AVIM_VERSION[[:space:]]*"\(.*\)"/\1/p' "$REPO_ROOT/src/version.h")"
AVIM_VERSION="${AVIM_VERSION:-unknown}"

# ---------------------------------------------------------------- the prefix

case "$PREFIX" in
    /*) ;;
    *)  PREFIX="$PWD/$PREFIX" ;;
esac
while [ "${#PREFIX}" -gt 1 ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done
case "$PREFIX" in
    *[!A-Za-z0-9_./+@-]*) die "the install directory may only contain letters, digits and _ . / + @ -: $PREFIX" ;;
esac
[ "$PREFIX" != "/" ] && [ "$PREFIX" != "$HOME" ] || die "refusing to use $PREFIX: choose a directory for aVim only"

# The directory is removed as a whole when aVim is uninstalled, so only use one
# that is new, empty or made by this installer.
if [ -e "$PREFIX" ] && [ ! -f "$PREFIX/$STAMP" ] && [ -n "$(ls -A "$PREFIX" 2>/dev/null)" ]; then
    die "$PREFIX exists and was not made by the aVim installer; choose another directory with --prefix"
fi

if [ -z "$JOBS" ]; then
    JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
fi
case "$JOBS" in ''|*[!0-9]*) die "--jobs needs a number" ;; esac

LOG="$(mktemp "${TMPDIR:-/tmp}/avim-build.XXXXXX")"

# ------------------------------------------------------------- dependencies

# A C compiler, make and the curses header and library are what the build needs.
have_build_deps() {
    local cc='' c t
    command -v make >/dev/null 2>&1 || return 1
    for c in cc gcc clang; do
        if command -v "$c" >/dev/null 2>&1; then cc="$c"; break; fi
    done
    [ -n "$cc" ] || return 1
    t="$(mktemp -d "${TMPDIR:-/tmp}/avim-deps.XXXXXX")"
    printf '#include <curses.h>\nint main(void) { initscr(); endwin(); return 0; }\n' > "$t/t.c"
    if "$cc" "$t/t.c" -o "$t/t" -lncurses >/dev/null 2>&1; then
        rm -rf "$t"; return 0
    fi
    rm -rf "$t"; return 1
}

SUDO=""
# Ask for the sudo password now, in plain view, before the bar takes the line.
need_root() {
    if [ "$(id -u)" -ne 0 ]; then
        command -v sudo >/dev/null 2>&1 ||
            die "installing packages needs root and sudo is not available.  Install: $*  then run this script again (or use --no-deps)"
        SUDO="sudo"
        bar_clear
        log "The build tools are installed with sudo, enter your password if asked"
        sudo -v || die "sudo did not work"
    fi
}

PM_PACKAGES=""
pm_install() {
    case "$PKG_MGR" in
        apt-get)
            $SUDO apt-get update
            $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential libncurses-dev ;;
        dnf)         $SUDO dnf install -y gcc make ncurses-devel ;;
        yum)         $SUDO yum install -y gcc make ncurses-devel ;;
        pacman)      $SUDO pacman -S --needed --noconfirm base-devel ncurses ;;
        zypper)      $SUDO zypper --non-interactive install gcc make ncurses-devel ;;
        apk)         $SUDO apk add build-base ncurses-dev ;;
        xbps-install) $SUDO xbps-install -Sy base-devel ncurses-devel ;;
    esac
}

install_deps_linux() {
    case "$PKG_MGR" in
        apt-get)      PM_PACKAGES="build-essential libncurses-dev" ;;
        dnf|yum|zypper) PM_PACKAGES="gcc make ncurses-devel" ;;
        pacman)       PM_PACKAGES="base-devel ncurses" ;;
        apk)          PM_PACKAGES="build-base ncurses-dev" ;;
        xbps-install) PM_PACKAGES="base-devel ncurses-devel" ;;
        *) die "no known package manager found.  Install a C compiler, make and the ncurses development files, then run this script again" ;;
    esac
    need_root $PM_PACKAGES
    log "Installing $PM_PACKAGES with $PKG_MGR"
    run_step "Installing build tools" 4 20 pm_install
}

clt_install() {
    xcode-select --install >/dev/null 2>&1 || true
    until xcode-select -p >/dev/null 2>&1; do sleep 5; done
}

install_deps_macos() {
    if ! xcode-select -p >/dev/null 2>&1; then
        log "Installing the Command Line Tools (a compiler and make; the full Xcode is not needed)"
        STEP_NOTE="confirm the window that opened" run_step "Installing Command Line Tools" 4 20 clt_install
    fi
}

# ------------------------------------------------------------------ the work

bar_start
bar_set 1 "Checking the system"
describe_platform
bar_set 4 "Looking for build tools"

if have_build_deps; then
    log "Build tools found"
elif [ "$INSTALL_DEPS" -eq 1 ]; then
    case "$PLATFORM" in
        linux) install_deps_linux ;;
        macos) install_deps_macos ;;
    esac
    have_build_deps || die "a C compiler, make or the ncurses headers are still missing"
else
    die "a C compiler, make or the ncurses headers are missing (installing them was turned off with --no-deps)"
fi

log "Building aVim $AVIM_VERSION in $REPO_ROOT/src with $JOBS jobs"
cd "$REPO_ROOT/src"
bar_set 20 "Preparing the build"
# Start from a clean state: an earlier build may have used other options.
make distclean >/dev/null 2>&1 || true
run_step "Configuring" 20 28 ./configure --prefix="$PREFIX" \
    --with-features=huge --enable-terminal --disable-gui --without-x \
    --with-tlib=ncurses

# A dry run tells how many files there are to compile, which the bar follows.
PROG_TOTAL="$(make -n 2>/dev/null | grep -c -- ' -c ' || true)"
PROG_PATTERN=' -c '
[ "${PROG_TOTAL:-0}" -ge 20 ] || PROG_TOTAL=''
run_step "Compiling" 28 90 make -j"$JOBS"

# An earlier install is moved aside while the new one is copied in, and moved
# back when that fails or is interrupted, so that aVim keeps working.
PREVIOUS=''
restore_previous() {
    if [ -n "$PREVIOUS" ] && [ -d "$PREVIOUS" ]; then
        rm -rf "$PREFIX"
        mv "$PREVIOUS" "$PREFIX" && printf '%swarning:%s the install failed, the version that was installed before is back in %s\n' "$Y$B" "$N" "$PREFIX" >&2
    fi
}
if [ -f "$PREFIX/$STAMP" ]; then
    rm -rf "$PREFIX.previous"
    if mv "$PREFIX" "$PREFIX.previous" 2>/dev/null; then
        PREVIOUS="$PREFIX.previous"
        trap 'restore_previous; ui_cleanup' EXIT
    else
        warn "cannot keep the version that is installed now, there is no permission to move $PREFIX"
    fi
fi
mkdir -p "$PREFIX"
printf 'version=%s\n' "$AVIM_VERSION" > "$PREFIX/$STAMP"
run_step "Installing in $PREFIX" 90 96 make install

[ -x "$PREFIX/bin/avim" ] || die "the build finished but $PREFIX/bin/avim is missing"
if [ -n "$PREVIOUS" ]; then
    trap ui_cleanup EXIT
    rm -rf "$PREVIOUS"
    PREVIOUS=''
fi

# ---------------------------------------------------- the shell environment

# Remove the aVim block from a startup file; blank lines around it go too.
strip_block() {
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
        $0 == b { skip = 1; if (held > 0) held--; next }
        $0 == e { skip = 0; next }
        skip { next }
        /^$/ { held++; next }
        { while (held > 0) { print ""; held-- } print }
        END { while (held > 0) { print ""; held-- } }
    ' "$1"
}

add_block() {
    local f="$1" tmp
    mkdir -p "$(dirname "$f")"
    [ -e "$f" ] || : > "$f"
    tmp="$(mktemp "${TMPDIR:-/tmp}/avim-rc.XXXXXX")"
    strip_block "$f" > "$tmp"
    {
        cat "$tmp"
        [ ! -s "$tmp" ] || printf '\n'
        printf '%s\n' "$MARK_BEGIN"
        printf '# Added by the aVim installer, removed by scripts/uninstall/uninstall.sh\n'
        printf 'export AVIM_HOME="%s"\n' "$PREFIX"
        printf 'case ":$PATH:" in\n'
        printf '    *":$AVIM_HOME/bin:"*) ;;\n'
        printf '    *) export PATH="$PATH:$AVIM_HOME/bin" ;;\n'
        printf 'esac\n'
        printf '%s\n' "$MARK_END"
    } > "$tmp.new"
    cat "$tmp.new" > "$f"      # not mv: keeps symlinked dotfiles and permissions
    rm -f "$tmp" "$tmp.new"
    log "Updated $f"
}

setup_shells() {
    local login="" f shell_name zdot
    shell_name="$(basename "${SHELL:-}")"

    # bash: interactive shells read .bashrc, login shells the first of these.
    # (A Mac opens a login shell in every terminal window.)
    for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [ -e "$f" ]; then login="$f"; break; fi
    done
    [ -n "$login" ] || login="$HOME/.profile"
    add_block "$login"
    if [ -e "$HOME/.bashrc" ] || [ "$shell_name" = bash ]; then
        add_block "$HOME/.bashrc"
    fi

    # zsh, the default shell of macOS: .zshenv is read by every zsh.
    zdot="${ZDOTDIR:-$HOME}"
    if [ "$shell_name" = zsh ] || [ -e "$zdot/.zshrc" ] || [ -e "$zdot/.zshenv" ] || [ "$PLATFORM" = macos ]; then
        add_block "$zdot/.zshenv"
    fi

    # fish
    if [ "$shell_name" = fish ] || command -v fish >/dev/null 2>&1; then
        f="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/avim.fish"
        mkdir -p "$(dirname "$f")"
        {
            printf '%s, removed by scripts/uninstall/uninstall.sh\n' "$FISH_MARK"
            printf 'set -gx AVIM_HOME "%s"\n' "$PREFIX"
            printf 'if not contains -- "$AVIM_HOME/bin" $PATH\n'
            printf '    set -gx PATH $PATH "$AVIM_HOME/bin"\n'
            printf 'end\n'
        } > "$f"
        log "Wrote $f"
    fi
}

if [ "$SET_PATH" -eq 1 ]; then
    bar_set 97 "Setting up your shell"
    setup_shells
else
    log "Leaving the shell startup files alone (--no-path)"
fi

# ----------------------------------------------------------- the settings file

bar_set 98 "Setting up ~/.avimrc"
setup_avimrc "$REPO_ROOT/runtime/avimrc_template.vim"

# ------------------------------------------------------------------- done

rm -f "$LOG"
bar_finish "aVim $AVIM_VERSION is installed"
printf '\n'
"$PREFIX/bin/avim" --version | sed -n '1,2p'
printf '\n%saVim is installed in %s%s\n' "$G$B" "$PREFIX" "$N"
if [ -e "$AVIMRC" ]; then printf 'Your settings are in %s\n' "$AVIMRC"; fi
if [ "$SET_PATH" -eq 1 ]; then
    printf 'Open a new terminal and type  avim\n'
    printf 'In this terminal, first run:  export PATH="$PATH:%s/bin"\n' "$PREFIX"
else
    printf 'Start it with  %s/bin/avim\n' "$PREFIX"
fi
