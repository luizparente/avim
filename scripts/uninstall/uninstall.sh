#!/usr/bin/env bash
#
# aVim uninstaller for Linux, macOS and Windows shells (Git Bash, MSYS2, Cygwin).
#
# Removes what scripts/install/install.sh (or quick_install.sh) set up: the
# install directory (default: ~/.avim) and the AVIM_HOME and PATH lines the
# installer added to your shell startup files.  A progress bar shows how far it
# is.  On Windows shells it hands over to uninstall.ps1.
#
# It does not remove the build tools that were installed for the build (the
# compiler, make, ncurses), and it leaves your own files alone: ~/.avimrc,
# ~/.vimrc, ~/.vim, ~/.viminfo and the like.
#
# Usage: scripts/uninstall/uninstall.sh [options]
#
#   --prefix DIR   the install directory
#                  (default: $AVIM_HOME, else the one in your shell startup
#                  files, else ~/.avim)
#   -y, --yes      do not ask for confirmation
#   -h, --help     show this text

set -euo pipefail

PREFIX=""
ASSUME_YES=0

MARK_BEGIN='# >>> avim >>>'
MARK_END='# <<< avim <<<'
FISH_MARK='# aVim installer'
STAMP='.avim-install'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)  [ $# -ge 2 ] || die "--prefix needs a directory"; PREFIX="$2"; shift 2 ;;
        --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
        -y|--yes)  ASSUME_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

# ------------------------------------------------- which system is this?

detect_platform
case "$PLATFORM" in
    linux|macos) ;;
    windows)
        ps_args=()
        [ -z "$PREFIX" ] || ps_args+=(-Prefix "$(cygpath -w "$PREFIX")")
        [ "$ASSUME_YES" -eq 0 ] || ps_args+=(-Yes)
        printf 'Detected %s: handing over to uninstall.ps1\n' "$OS_NAME"
        delegate_to_powershell "$SCRIPT_DIR/uninstall.ps1" ${ps_args[@]+"${ps_args[@]}"}
        ;;
    *) die "$OS_NAME is not supported" ;;
esac

ZDOT="${ZDOTDIR:-$HOME}"
RC_FILES=(
    "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"
    "$ZDOT/.zshenv" "$ZDOT/.zshrc" "$ZDOT/.zprofile"
)
FISH_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/avim.fish"

# ---------------------------------------------------------- find the prefix

if [ -z "$PREFIX" ] && [ -n "${AVIM_HOME:-}" ]; then
    PREFIX="$AVIM_HOME"
fi
if [ -z "$PREFIX" ]; then
    for f in "${RC_FILES[@]}"; do
        [ -f "$f" ] || continue
        p="$(awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
            $0 == b { inb = 1; next }
            $0 == e { inb = 0 }
            inb && /^export AVIM_HOME="/ { sub(/^export AVIM_HOME="/, ""); sub(/"$/, ""); print; exit }
        ' "$f")"
        if [ -n "$p" ]; then PREFIX="$p"; break; fi
    done
fi
PREFIX="${PREFIX:-$HOME/.avim}"
while [ "${#PREFIX}" -gt 1 ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done

# ------------------------------------------------------------- what is there

found_dir=0
if [ -f "$PREFIX/$STAMP" ]; then
    found_dir=1
    case "$PREFIX" in
        /|"$HOME"|"") die "refusing to remove $PREFIX" ;;
    esac
elif [ -e "$PREFIX" ]; then
    warn "$PREFIX was not made by the aVim installer, leaving it alone"
fi

profiles=()
for f in "${RC_FILES[@]}"; do
    if [ -f "$f" ] && grep -qxF "$MARK_BEGIN" "$f"; then profiles+=("$f"); fi
done
fish_found=0
if [ -f "$FISH_FILE" ] && grep -qF "$FISH_MARK" "$FISH_FILE"; then fish_found=1; fi

if [ "$found_dir" -eq 0 ] && [ "${#profiles[@]}" -eq 0 ] && [ "$fish_found" -eq 0 ]; then
    log "aVim is not installed (nothing in $PREFIX or in the shell startup files)"
    exit 0
fi

printf 'Detected %s (%s).  This will remove:\n' "$OS_NAME" "$ARCH"
if [ "$found_dir" -eq 1 ]; then printf '  %s\n' "$PREFIX"; fi
for f in ${profiles[@]+"${profiles[@]}"}; do printf '  the aVim lines in %s\n' "$f"; done
if [ "$fish_found" -eq 1 ]; then printf '  %s\n' "$FISH_FILE"; fi

if [ "$ASSUME_YES" -ne 1 ] && [ -t 0 ]; then
    printf 'Continue? [y/N] '
    read -r answer
    case "$answer" in y|Y|yes|YES) ;; *) die "cancelled" ;; esac
fi

# ----------------------------------------------------------------- remove it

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

# The bar moves through the steps that there are: each file, then the directory.
steps=$(( ${#profiles[@]} + fish_found + found_dir ))
done_steps=0
LOG="$(mktemp "${TMPDIR:-/tmp}/avim-uninstall.XXXXXX")"

next_step() {
    done_steps=$(( done_steps + 1 ))
    bar_set $(( 5 + 90 * done_steps / steps )) "$1"
}

bar_start
bar_set 5 "Removing aVim"

for f in ${profiles[@]+"${profiles[@]}"}; do
    tmp="$(mktemp "${TMPDIR:-/tmp}/avim-rc.XXXXXX")"
    strip_block "$f" > "$tmp"
    cat "$tmp" > "$f"          # not mv: keeps symlinked dotfiles and permissions
    rm -f "$tmp"
    log "Cleaned $f"
    next_step "Cleaned the shell startup files"
done

if [ "$fish_found" -eq 1 ]; then
    rm -f "$FISH_FILE"
    log "Removed $FISH_FILE"
    next_step "Removed the fish settings"
fi

if [ "$found_dir" -eq 1 ]; then
    run_step "Removing $PREFIX" "$BAR_PCT" 95 rm -rf "$PREFIX"
    log "Removed $PREFIX"
fi

rm -f "$LOG"
bar_finish "aVim is uninstalled"
printf '\n'
printf 'Terminals that are open keep the old PATH until you close them.\n'
printf 'The build tools that were installed for the build are still there.\n'
if [ -e "$HOME/.avimrc" ]; then printf 'Your settings in %s/.avimrc are still there too.\n' "$HOME"; fi
