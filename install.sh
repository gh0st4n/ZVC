#!/bin/sh

# ZVC installer
#
# From a clone:   sudo sh install.sh
# One-liner:      curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/main/install.sh | sudo sh
#                 wget -qO- https://raw.githubusercontent.com/gh0st4n/ZVC/main/install.sh | sudo sh
#
# Without a local zvc.sh next to this script (the one-liner case), zvc.sh is
# downloaded from the release tag pinned below and checked against the pinned
# SHA-256 before anything is installed.
#
# Environment (all optional):
#   ZVC_BIN       where to install the zvc command   (default: /usr/local/bin/zvc)
#   ZVC_ROOT      where Zig versions are stored      (default: /opt/zvc)
#   ZVC_REF       tag/branch to download zvc.sh from (default: the pinned tag)
#                 e.g. ZVC_REF=main   (NOT verified: there is no pinned checksum)
#   ZVC_SHA256    expected SHA-256 of the downloaded zvc.sh (overrides the pinned one)
#   ZVC_REPO      GitHub repository                  (default: gh0st4n/ZVC)
#   ZVC_RAW_BASE  full base URL to fetch zvc.sh from (mirrors / testing)
#   ZVC_ALLOW_HTTP=1   allow non-HTTPS URLs (testing only)

set -eu

# --- release pin: updated for every release, both lines are checked by tests/test.sh ---
PINNED_REF="v1.1"
PINNED_SHA256="55e1ff53df30065f8430092d64a65dcd062fbbfef91bcffc06f3c19337995d8f"

ZVC_ROOT="${ZVC_ROOT:-/opt/zvc}"
ZVC_BIN="${ZVC_BIN:-/usr/local/bin/zvc}"
ZVC_REPO="${ZVC_REPO:-gh0st4n/ZVC}"
ZVC_REF="${ZVC_REF:-$PINNED_REF}"
ZVC_ALLOW_HTTP="${ZVC_ALLOW_HTTP:-0}"
ZVC=""
TMPD=""

# Error function
err() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Info function
info() { printf '[INSTALL] %s\n' "$*"; }

have() { command -v "$1" >/dev/null 2>&1; }

cleanup() {
    if [ -n "$TMPD" ]; then rm -rf "$TMPD"; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# can_write <path>: is <path> (or its nearest existing parent) writable?
can_write() {
    p="$1"
    while [ ! -e "$p" ]; do p="$(dirname "$p")"; done
    [ -w "$p" ]
}

# Check privileges for the chosen locations
check_root() {
    if ! can_write "$ZVC_ROOT" || ! can_write "$(dirname "$ZVC_BIN")"; then
        err "this command requires root privileges (use sudo, or set ZVC_ROOT / ZVC_BIN to locations you own)"
    fi
}

# Install the given logical package names (curl tar xz coreutils)
install_pkgs() {
    pkgs=""
    for p in "$@"; do
        case "$p" in
            xz) if have apt-get; then pkgs="$pkgs xz-utils"; else pkgs="$pkgs xz"; fi ;;
            *)  pkgs="$pkgs $p" ;;
        esac
    done

    # shellcheck disable=SC2086  # word splitting of $pkgs is intended
    if   have xbps-install; then xbps-install -Sy $pkgs
    elif have pacman;       then pacman -S --noconfirm --needed $pkgs
    elif have apt-get;      then apt-get update && apt-get install -y $pkgs
    elif have dnf;          then dnf install -y $pkgs
    elif have zypper;       then zypper --non-interactive install $pkgs
    elif have apk;          then apk add $pkgs
    else return 1
    fi
}

# Install only what is actually missing
install_deps() {
    missing=""

    # curl OR wget is enough
    if ! have curl && ! have wget; then missing="$missing curl"; fi
    have tar || missing="$missing tar"
    # macOS tar can read .xz by itself
    if [ "$(uname -s)" != "Darwin" ]; then
        have xz || missing="$missing xz"
    fi
    # any SHA-256 tool is enough
    if ! have sha256sum && ! have shasum && ! have sha256 && ! have openssl; then
        missing="$missing coreutils"
    fi

    if [ -z "$missing" ]; then
        info "All dependencies are already available"
        return 0
    fi

    info "Missing dependencies:$missing, attempting to install..."
    # shellcheck disable=SC2086
    install_pkgs $missing || err "No supported package manager found. Please install manually:$missing"
    info "Dependencies installed successfully"
}

# fetch <url> <outfile>
fetch() {
    case "$1" in
        https://*) ;;
        http://*) [ "$ZVC_ALLOW_HTTP" = "1" ] || err "Refusing non-HTTPS URL: $1" ;;
        *) err "Unsupported URL: $1" ;;
    esac
    if have curl; then
        curl -fsSL --retry 2 -o "$2" "$1"
    elif have wget; then
        wget -q -O "$2" "$1"
    else
        err "curl or wget not found"
    fi
}

sha256_of() {
    if have sha256sum; then sha256sum "$1" | cut -d' ' -f1
    elif have shasum; then shasum -a 256 "$1" | cut -d' ' -f1
    elif have sha256; then sha256 -q "$1"
    elif have openssl; then openssl dgst -sha256 "$1" | sed 's/^.*= *//'
    else err "No SHA-256 tool found (need sha256sum, shasum, sha256 or openssl)"
    fi
}

# Download zvc.sh (one-liner mode) and verify it.
download_zvc() {
    base="${ZVC_RAW_BASE:-https://raw.githubusercontent.com/${ZVC_REPO}/${ZVC_REF}}"
    TMPD="$(mktemp -d "${TMPDIR:-/tmp}/zvc-install.XXXXXX")" || err "Cannot create a temp directory"

    info "Downloading ${base}/zvc.sh ..."
    fetch "${base}/zvc.sh" "${TMPD}/zvc.sh" || err "Download failed: ${base}/zvc.sh"

    want="${ZVC_SHA256:-}"
    if [ -z "$want" ] && [ -z "${ZVC_RAW_BASE:-}" ] && [ "$ZVC_REPO" = "gh0st4n/ZVC" ] && [ "$ZVC_REF" = "$PINNED_REF" ]; then
        want="$PINNED_SHA256"
    fi

    if [ -n "$want" ]; then
        got="$(sha256_of "${TMPD}/zvc.sh")"
        [ -n "$got" ] || err "Could not compute the SHA-256 of zvc.sh"
        want="$(printf '%s' "$want" | tr 'A-F' 'a-f')"
        [ "$got" = "$want" ] || err "Checksum mismatch for zvc.sh (expected ${want}, got ${got}). Nothing was installed."
        info "SHA-256 verified"
    else
        info "WARNING: zvc.sh is NOT verified (no pinned checksum for ZVC_REF=${ZVC_REF}). Set ZVC_SHA256 to verify it."
    fi
    ZVC="${TMPD}/zvc.sh"
}

# Where does zvc.sh come from? A local copy only when this script is run as
# install.sh from a clone; when piped (curl | sh) a zvc.sh in the current
# directory is NEVER used.
locate_zvc() {
    case "${0##*/}" in
        install.sh)
            src_dir="$(cd "$(dirname -- "$0")" && pwd)"
            if [ -f "${src_dir}/zvc.sh" ]; then
                ZVC="${src_dir}/zvc.sh"
                info "Using local ${ZVC}"
                return 0
            fi
            ;;
    esac
    download_zvc
}

# Setup ZVC installation
setup_zvc() {
    locate_zvc
    [ -f "$ZVC" ] || err "zvc.sh not found"
    sh -n "$ZVC" || err "zvc.sh has a syntax error; refusing to install it"

    info "Creating directory $ZVC_ROOT ..."
    mkdir -p "$ZVC_ROOT"

    info "Installing zvc to $ZVC_BIN ..."
    mkdir -p "$(dirname "$ZVC_BIN")"
    # copy next to the target, then rename: replacing a running/old copy is atomic
    tmp="${ZVC_BIN}.new.$$"
    cp "$ZVC" "$tmp"
    chmod 755 "$tmp"
    mv -f "$tmp" "$ZVC_BIN"

    installed="$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$ZVC_BIN" | head -n 1)"
    info "ZVC ${installed} successfully installed!"
    info "Run 'zvc -h' to check available commands"
}

# Main function
main() {
    check_root
    install_deps
    setup_zvc
}

main "$@"
