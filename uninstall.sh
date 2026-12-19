#!/bin/sh

# ZVC uninstaller
#
# From a clone:   sudo sh uninstall.sh [-y] [--keep-zig]
# One-liner:      curl -fsSL https://raw.githubusercontent.com/gh0st4n/ZVC/main/uninstall.sh | sudo sh
#                 wget -qO- https://raw.githubusercontent.com/gh0st4n/ZVC/main/uninstall.sh | sudo sh
#                 (skip the confirmation: ... | sudo sh -s -- -y)
#
# Environment (optional): ZVC_ROOT, ZVC_BIN, ZVC_BIN_DIR (same as install.sh / zvc.sh)

set -eu

ZVC_ROOT="${ZVC_ROOT:-/opt/zvc}"
ZVC_BIN="${ZVC_BIN:-/usr/local/bin/zvc}"
ZVC_BIN_DIR="${ZVC_BIN_DIR:-/usr/local/bin}"

err() { printf 'Error: %s\n' "$*" >&2; exit 1; }
info() { printf '[UNINSTALL] %s\n' "$*"; }

usage() {
  cat << EOF
ZVC uninstaller

Usage: sudo sh uninstall.sh [-y|--yes] [--keep-zig]
  -y, --yes     do not ask for confirmation
  --keep-zig    only remove the zvc command, keep the installed Zig versions
  -h, --help    show this help

Via pipe:  curl -fsSL <url>/uninstall.sh | sudo sh -s -- -y
EOF
}

# can_write <path>: is <path> (or its nearest existing parent) writable?
can_write() {
  p="$1"
  while [ ! -e "$p" ]; do p="$(dirname "$p")"; done
  [ -w "$p" ]
}

root() {
  if ! can_write "$ZVC_ROOT" || ! can_write "$(dirname "$ZVC_BIN")" || ! can_write "$ZVC_BIN_DIR"; then
    err "this command requires root privileges (use sudo)"
  fi
}

# Ask on the terminal. When piped (curl | sh) stdin is the script itself, so
# the answer is read from /dev/tty instead.
confirm() {
  if [ "$ASSUME_YES" -eq 1 ]; then return 0; fi
  if [ -t 0 ]; then
    printf '%s [y/N] ' "$1"
    read -r answer || answer=""
  elif ( : </dev/tty ) 2>/dev/null; then
    printf '%s [y/N] ' "$1" >/dev/tty
    read -r answer </dev/tty || answer=""
  else
    err "no terminal available to ask for confirmation; re-run with -y (e.g. ... | sudo sh -s -- -y)"
  fi
  case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

clean() {
  case "$ZVC_ROOT" in
    /?*) ;;
    *) err "ZVC_ROOT must be an absolute path (got: '${ZVC_ROOT}')" ;;
  esac

  if [ "$KEEP_ZIG" -eq 0 ] && [ -d "$ZVC_ROOT" ]; then
    count=0
    for d in "$ZVC_ROOT"/zig-*; do
      if [ -d "$d" ]; then count=$((count + 1)); fi
    done
    confirm "Remove ${ZVC_ROOT} and the ${count} Zig build(s) inside it?" || err "aborted"

    # only touch what ZVC itself creates; foreign files in the folder are kept
    info "Removing Zig builds from ${ZVC_ROOT}..."
    for d in "$ZVC_ROOT"/zig-* "$ZVC_ROOT"/.stage.*; do
      [ -e "$d" ] || continue
      rm -rf "$d"
    done
    if rmdir "$ZVC_ROOT" 2>/dev/null; then
      info "Removed ${ZVC_ROOT}"
    else
      info "${ZVC_ROOT} is not empty (contains files not created by ZVC), leaving it in place"
    fi
  elif [ "$KEEP_ZIG" -eq 1 ]; then
    info "Keeping ${ZVC_ROOT} (--keep-zig)"
  else
    info "${ZVC_ROOT} not found, skipping"
  fi

  if [ -f "$ZVC_BIN" ] || [ -L "$ZVC_BIN" ]; then
    info "Removing ${ZVC_BIN}..."
    rm -f "$ZVC_BIN"
  else
    info "${ZVC_BIN} not found, skipping"
  fi

  # Remove the default zig symlink, but only if it points into ZVC_ROOT
  link="${ZVC_BIN_DIR}/zig"
  if [ -L "$link" ]; then
    target="$(readlink "$link" || true)"
    case "$target" in
      "${ZVC_ROOT}"/*)
        if [ "$KEEP_ZIG" -eq 0 ]; then
          info "Removing default zig symlink..."
          rm -f "$link"
        fi
        ;;
      *) info "${link} is not managed by ZVC, leaving it in place" ;;
    esac
  fi

  info "ZVC successfully removed!"
  info "Run 'hash -r' or open a new terminal to clear command cache"
}

main() {
  ASSUME_YES=0
  KEEP_ZIG=0
  for arg in "$@"; do
    case "$arg" in
      -y|--yes)   ASSUME_YES=1 ;;
      --keep-zig) KEEP_ZIG=1 ;;
      -h|--help)  usage; exit 0 ;;
      *) err "unknown option: $arg (use -y, --yes, --keep-zig)" ;;
    esac
  done
  root
  clean
}

main "$@"
