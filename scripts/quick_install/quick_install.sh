#!/usr/bin/env bash
#
# aVim quick installer for Linux, macOS and Windows shells (Git Bash, MSYS2,
# Cygwin).
#
# Downloads the aVim source from GitHub to a temporary folder, builds and
# installs it there like scripts/install/install.sh does, sets up your shell
# so that `avim` starts it from any terminal, and removes the temporary folder.
# You do not need to have the source code, or any build tool, beforehand.  A
# progress bar shows the download and then the build.
#
#   curl -fsSL https://raw.githubusercontent.com/luizparente/avim/master/scripts/quick_install/quick_install.sh | bash
#
# Options go after `bash -s --`, see scripts/install/install.sh --help:
#
#   curl -fsSL <url> | bash -s -- --prefix ~/tools/avim --no-deps
#
# The system is detected by install.sh, which this script runs after the
# download: Linux and macOS are built right here, on Windows shells it hands
# over to install.ps1.
#
# Environment variables:
#   AVIM_REPO      GitHub repository to download (default: luizparente/avim)
#   AVIM_REF       branch, tag or commit to download (default: master)
#   AVIM_PREFIX    where to install (default: ~/.avim)

set -euo pipefail

REPO="${AVIM_REPO:-luizparente/avim}"
REF="${AVIM_REF:-master}"
# For testing, AVIM_ARCHIVE_URL can point at any .tar.gz of the source tree.
URL="${AVIM_ARCHIVE_URL:-https://github.com/$REPO/archive/$REF.tar.gz}"

TTY=0
if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; then TTY=1; fi
B=''; G=''; R=''; D=''; N=''
if [ "$TTY" -eq 1 ] && [ -z "${NO_COLOR:-}" ]; then
    B=$'\033[1m'; G=$'\033[32m'; R=$'\033[31m'; D=$'\033[2m'; N=$'\033[0m'
fi
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) FULL='█'; EMPTY='░'; DONE='✔'; SPIN=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏') ;;
    *)                                  FULL='#'; EMPTY='-'; DONE='v'; SPIN=('|' '/' '-' '\') ;;
esac

log() { printf '%s==>%s %s\n' "$G$B" "$N" "$*"; }
die() {
    if [ "$TTY" -eq 1 ]; then printf '\r\033[K'; fi
    printf '%serror:%s %s\n' "$R$B" "$N" "$*" >&2
    exit 1
}

case "${1:-}" in
    -h|--help)
        if [ -f "$0" ]; then
            sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
        else
            echo "See the top of scripts/quick_install/quick_install.sh in the aVim repository."
        fi
        exit 0 ;;
esac

command -v tar >/dev/null 2>&1 || die "tar is needed to unpack the download"
if command -v curl >/dev/null 2>&1; then
    fetch() { curl -fsSL "$1" -o "$2"; }
elif command -v wget >/dev/null 2>&1; then
    fetch() { wget -q "$1" -O "$2"; }
else
    die "curl or wget is needed to download aVim"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/avim-install.XXXXXX")"
CHILD=''
cleanup() {
    if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then kill "$CHILD" 2>/dev/null || true; fi
    if [ "$TTY" -eq 1 ]; then printf '\033[?25h'; fi
    rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# draw PERCENT TEXT:  [████████░░░░░░░░]  52% ⠹ text
draw() {
    local pct="$1" text="$2" cols w filled i full='' empty='' spin
    cols="$(tput cols 2>/dev/null || echo 80)"
    w=$(( cols - 34 )); [ "$w" -gt 36 ] && w=36; [ "$w" -lt 10 ] && w=10
    filled=$(( pct * w / 100 ))
    i=0
    while [ "$i" -lt "$filled" ]; do full="$full$FULL"; i=$((i + 1)); done
    while [ "$i" -lt "$w" ]; do empty="$empty$EMPTY"; i=$((i + 1)); done
    SPIN_I=$(( (${SPIN_I:-0} + 1) % ${#SPIN[@]} ))
    spin="${SPIN[$SPIN_I]}"
    if [ "$pct" -ge 100 ]; then spin="$DONE"; fi
    printf '\r\033[K%s[%s%s%s%s]%s %3d%% %s%s%s %s' "$G" "$full" "$D" "$empty" "$G" "$N" "$pct" "$G" "$spin" "$N" "$text"
}

log "[1/3] Downloading $URL"
if [ "$TTY" -eq 1 ]; then
    # The size of the download is not known in advance (GitHub streams it), so
    # the bar shows how much has arrived and fills up the more there is.
    printf '\033[?25l'
    fetch "$URL" "$TMP/avim.tar.gz" &
    CHILD=$!
    while kill -0 "$CHILD" 2>/dev/null; do
        size=0
        if [ -f "$TMP/avim.tar.gz" ]; then size="$(wc -c < "$TMP/avim.tar.gz")"; size=$((size + 0)); fi
        draw $(( 95 * size / (size + 12582912) )) "$(( size / 1048576 )).$(( size % 1048576 * 10 / 1048576 )) MB"
        sleep 0.2
    done
    wait "$CHILD" && rc=0 || rc=$?
    CHILD=''
    printf '\033[?25h'
    if [ "$rc" -ne 0 ]; then
        printf '\r\033[K'
        die "could not download $URL (is the repository public, and does '$REF' exist?)"
    fi
    size="$(wc -c < "$TMP/avim.tar.gz")"; size=$((size + 0))
    draw 100 "$(( size / 1048576 )).$(( size % 1048576 * 10 / 1048576 )) MB"
    printf '\n'
else
    fetch "$URL" "$TMP/avim.tar.gz" ||
        die "could not download $URL (is the repository public, and does '$REF' exist?)"
fi

log "[2/3] Unpacking"
mkdir "$TMP/src"
tar -xzf "$TMP/avim.tar.gz" -C "$TMP/src" --strip-components=1
rm -f "$TMP/avim.tar.gz"
[ -f "$TMP/src/scripts/install/install.sh" ] ||
    die "the download has no scripts/install/install.sh: is '$REF' an aVim version with the installer?"

log "[3/3] Building and installing"
# Run it as a child, so that the temporary folder is removed afterwards.
bash "$TMP/src/scripts/install/install.sh" "$@"
