#!/bin/sh
# ZVC - Zig Version Control
# Simple tool to download, manage, remove and use multiple Zig versions.
#
# Layout:
#   Root folder : /opt/zvc                          (override: ZVC_ROOT)
#   Sub folder  : /opt/zvc/zig-<arch>-<os>-<version>
#   Default zig : /usr/local/bin/zig -> symlink     (override: ZVC_BIN_DIR)
#
# Environment:
#   ZVC_ROOT        install root (default: /opt/zvc)
#   ZVC_BIN_DIR     directory of the default 'zig' symlink (default: /usr/local/bin)
#   ZVC_INDEX_URL   Zig download index (default: https://ziglang.org/download/index.json)
#   ZVC_ALLOW_HTTP  set to 1 to allow non-HTTPS URLs (testing only)
#
# Use:
#   [+] zvc -i, --install [<version>|latest] [arch]   (no version: read .zigversion)
#   [-] zvc -l, --list [download|system]
#   [+] zvc -r, --remove <version|all> [arch]
#   [-] zvc -u, --use [<version>|latest] [arch] [-- <zig args>]
#   [+] zvc -s, --set <version|latest> [arch]
#   [+] zvc -d, --disable
#   [-] zvc -h, --help
#   [-] zvc -v, --version
#
# [+] needs write access to ZVC_ROOT / ZVC_BIN_DIR (use sudo for the defaults).

set -eu

VERSION="1.1"
ZVC_ROOT="${ZVC_ROOT:-/opt/zvc}"
ZVC_BIN_DIR="${ZVC_BIN_DIR:-/usr/local/bin}"
INDEX_URL="${ZVC_INDEX_URL:-https://ziglang.org/download/index.json}"
ZVC_ALLOW_HTTP="${ZVC_ALLOW_HTTP:-0}"

ZVC_TMP=""      # temp dir (index cache), removed on exit
ZVC_STAGE=""    # staging dir inside ZVC_ROOT for atomic installs, removed on exit
INDEX_FILE=""   # local copy of index.json (set by load_index)

# ---------------------------------------------------------------- utilities

err()  { printf 'ZVC Error: %s\n' "$*" >&2; exit 1; }
info() { printf '[ZVC] %s\n' "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }

cleanup() {
  if [ -n "$ZVC_TMP" ]; then rm -rf "$ZVC_TMP"; fi
  if [ -n "$ZVC_STAGE" ]; then rm -rf "$ZVC_STAGE"; fi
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

need_write() {
  can_write "$1" || err "No write permission for $1. Run with sudo, or set ZVC_ROOT / ZVC_BIN_DIR to a directory you own."
}

case "$ZVC_ROOT" in
  /?*) ;;
  *) err "ZVC_ROOT must be an absolute path (got: '${ZVC_ROOT}')" ;;
esac
case "$ZVC_BIN_DIR" in
  /?*) ;;
  *) err "ZVC_BIN_DIR must be an absolute path (got: '${ZVC_BIN_DIR}')" ;;
esac

# valid_token <string>: only [0-9A-Za-z.+_-], must not start with '-' or '.'
valid_token() {
  case "$1" in
    ""|-*|.*|*[!0-9A-Za-z.+_-]*) return 1 ;;
  esac
  return 0
}

# canon_arch <name>: normalize/whitelist an arch or variant name
canon_arch() {
  case "$1" in
    x86_64|amd64)                             printf 'x86_64\n' ;;
    aarch64|arm64)                            printf 'aarch64\n' ;;
    arm|armv7l|armv6l|armv7a|armv7)           printf 'arm\n' ;;
    x86|i386|i686)                            printf 'x86\n' ;;
    riscv64|powerpc64le|powerpc|loongarch64|s390x) printf '%s\n' "$1" ;;
    source|src)                               printf 'source\n' ;;
    bootstrap)                                printf 'bootstrap\n' ;;
    *) return 1 ;;
  esac
}

detect_arch() {
  canon_arch "$(uname -m)" || err "Unsupported architecture: $(uname -m)"
}

detect_os() {
  case "$(uname -s)" in
    Linux)  printf 'linux\n' ;;
    Darwin) printf 'macos\n' ;;
    *) err "Unsupported OS: $(uname -s)" ;;
  esac
}

repeat_char() {   # repeat_char <count>  (prints a horizontal rule)
  rc_n="$1"; rc_s=""; rc_i=0
  while [ "$rc_i" -lt "$rc_n" ]; do rc_s="${rc_s}─"; rc_i=$((rc_i + 1)); done
  printf '%s' "$rc_s"
}

# ---------------------------------------------------------------- networking

check_url() {
  case "$1" in
    https://*) ;;
    http://*) [ "$ZVC_ALLOW_HTTP" = "1" ] || err "Refusing non-HTTPS URL: $1" ;;
    *) err "Unsupported URL: $1" ;;
  esac
}

# fetch <url> <outfile> [quiet]
fetch() {
  check_url "$1"
  if have curl; then
    if [ "${3:-}" = "quiet" ]; then
      curl -fsSL --retry 2 -o "$2" "$1"
    else
      curl -fL --retry 2 --progress-bar -o "$2" "$1"
    fi
  elif have wget; then
    if [ "${3:-}" = "quiet" ]; then
      wget -q -O "$2" "$1"
    else
      wget -O "$2" "$1"
    fi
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

extract_xz() {   # extract_xz <archive> <dir>
  if have xz; then
    xz -dc "$1" | tar -xf - -C "$2"
  else
    tar -xJf "$1" -C "$2"
  fi
}

# ------------------------------------------------------------ index.json

# Minimal JSON walker (pure awk, no jq). Modes:
#   versions            -> one top-level key per line
#   list                -> "<version>\t<target>" for every target object
#   get <ver> <target>  -> "<tarball>\t<shasum>\t<master-version>"
# shellcheck disable=SC2016  # awk program, no shell expansion wanted
JSON_AWK='
function open_obj() {
  if (depth == 2) {
    if (mode == "versions") print path[2]
  } else if (depth == 3) {
    if (mode == "list") print path[2] "\t" path[3]
  }
}
function value(k, v) {
  if (depth == 2 && k == "version" && path[2] == "master") mver = v
  if (depth == 3 && path[2] == want_ver && path[3] == want_tgt) {
    if (k == "tarball") tar = v
    else if (k == "shasum") sha = v
  }
}
BEGIN { want_ver = ver ""; want_tgt = tgt "" }
{
  line = $0
  n = length(line)
  i = 1
  while (i <= n) {
    c = substr(line, i, 1)
    if (c == "\"") {
      s = ""
      i++
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == "\\") { i++; s = s substr(line, i, 1) }
        else if (c == "\"") break
        else s = s c
        i++
      }
      i++
      j = i
      while (j <= n && substr(line, j, 1) ~ /[ \t]/) j++
      if (substr(line, j, 1) == ":") { key = s; i = j + 1 }
      else { value(key, s); key = "" }
      continue
    }
    if (c == "{") { depth++; path[depth] = key; key = ""; open_obj() }
    else if (c == "}") { depth-- }
    i++
  }
}
END {
  if (mode == "get") {
    if (tar != "" && sha != "") print tar "\t" sha "\t" mver
  }
}
'

# Groups "<version>\t<target>" lines into VERSION / VARIANT / PLATFORM rows.
# shellcheck disable=SC2016
LIST_AWK='
function pretty(o) {
  if (o == "linux") return "Linux"
  if (o == "macos") return "MacOS"
  if (o == "windows") return "Windows"
  if (o == "freebsd") return "FreeBSD"
  if (o == "netbsd") return "NetBSD"
  if (o == "openbsd") return "OpenBSD"
  return o
}
function flush(   i, a) {
  if (cur == "") return
  if (has_src) printf "  %-12s %-14s %s\n", cur, "source", "All (Zig Source Code)"
  if (has_boot) printf "  %-12s %-14s %s\n", cur, "bootstrap", "All (Zig Bootstrap)"
  for (i = 1; i <= na; i++) {
    a = arch[i]
    printf "  %-12s %-14s %s\n", cur, a, oses[cur SUBSEP a]
  }
  print "  " div
}
BEGIN { FS = "\t" }
{
  v = $1; t = $2
  if (v != cur) { flush(); cur = v; na = 0; has_src = 0; has_boot = 0 }
  if (t == "src") has_src = 1
  else if (t == "bootstrap") has_boot = 1
  else {
    p = t; sub(/-[^-]*$/, "", p)
    o = t; sub(/^.*-/, "", o)
    k = cur SUBSEP p
    if (!(k in seen)) { seen[k] = 1; na++; arch[na] = p; oses[k] = pretty(o) }
    else oses[k] = oses[k] " / " pretty(o)
  }
}
END { flush() }
'

load_index() {
  if [ -n "$INDEX_FILE" ]; then return 0; fi
  if [ -z "$ZVC_TMP" ]; then
    ZVC_TMP="$(mktemp -d "${TMPDIR:-/tmp}/zvc.XXXXXX")" || err "Cannot create a temp directory"
  fi
  info "Fetching version index from ${INDEX_URL} ....."
  fetch "$INDEX_URL" "${ZVC_TMP}/index.json" quiet || err "Failed to download the version index"
  grep -q '"master"' "${ZVC_TMP}/index.json" || err "The downloaded version index looks invalid"
  INDEX_FILE="${ZVC_TMP}/index.json"
}

# json_query <mode> [version] [target]   (call load_index first, in the parent shell)
json_query() {
  [ -n "$INDEX_FILE" ] || err "internal error: index not loaded"
  awk -v mode="$1" -v ver="${2:-}" -v tgt="${3:-}" "$JSON_AWK" "$INDEX_FILE"
}

# ------------------------------------------------------ installed versions

# newest_dev_dir <name-prefix>: newest installed master build, e.g. zig-x86_64-linux-
newest_dev_dir() {
  for nd_d in "$ZVC_ROOT/$1"*-dev.*; do
    if [ -d "$nd_d" ]; then printf '%s\n' "${nd_d##*/}"; fi
  done | awk '
    {
      if (match($0, /[0-9]+\.[0-9]+\.[0-9]+-dev\.[0-9]+/)) {
        v = substr($0, RSTART, RLENGTH)
        sub(/-dev\./, ".", v)
        print v "\t" $0
      }
    }' | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -n 1 | cut -f2
}

# resolve_name <version> <arch> <os>: folder name of an installed build
resolve_name() {
  if [ "$1" = "master" ]; then
    case "$2" in
      source|bootstrap) rn_prefix="zig-$2-" ;;
      *)                rn_prefix="zig-$2-$3-" ;;
    esac
    newest_dev_dir "$rn_prefix"
  else
    case "$2" in
      source|bootstrap) printf 'zig-%s-%s\n' "$2" "$1" ;;
      *)                printf 'zig-%s-%s-%s\n' "$2" "$3" "$1" ;;
    esac
  fi
}

# latest_stable: highest x.y.z in the index (needs load_index)
latest_stable() {
  json_query versions \
    | grep '^[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$' \
    | sort -t. -k1,1nr -k2,2nr -k3,3nr \
    | head -n 1
}

# newest_installed_ver <arch> <os>: newest installed stable x.y.z of that variant
newest_installed_ver() {
  case "$1" in
    source|bootstrap) ni_prefix="zig-$1-" ;;
    *)                ni_prefix="zig-$1-$2-" ;;
  esac
  for ni_d in "$ZVC_ROOT/${ni_prefix}"*; do
    [ -d "$ni_d" ] || continue
    ni_v="${ni_d##*/}"
    printf '%s\n' "${ni_v#"$ni_prefix"}"
  done \
    | grep '^[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$' \
    | sort -t. -k1,1nr -k2,2nr -k3,3nr \
    | head -n 1
}

# resolve_alias <version> <arch>: 'latest'/'stable' -> newest INSTALLED stable version
resolve_alias() {
  case "$1" in
    latest|stable)
      ra_v="$(newest_installed_ver "$2" "$(detect_os)")"
      [ -n "$ra_v" ] || err "No stable Zig (${2}) is installed yet. Install one: zvc -i latest"
      printf '%s\n' "$ra_v"
      ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# pinned_version: project pin, searched from $PWD upwards.
#   .zigversion                          first line
#   build.zig.zon  .minimum_zig_version  (when no .zigversion is in that folder)
# Prints "<version><TAB><file>". Returns 3 when nothing is found.
pinned_version() {
  pv_dir="$PWD"
  while :; do
    if [ -f "${pv_dir}/.zigversion" ]; then
      pv_v="$(head -n 1 "${pv_dir}/.zigversion" | tr -d ' \t\r')"
      [ -n "$pv_v" ] || err "${pv_dir}/.zigversion is empty"
      valid_token "$pv_v" || err "Invalid version in ${pv_dir}/.zigversion: '${pv_v}'"
      printf '%s\t%s\n' "$pv_v" "${pv_dir}/.zigversion"
      return 0
    fi
    if [ -f "${pv_dir}/build.zig.zon" ]; then
      pv_v="$(sed -n 's/^[[:space:]]*\.minimum_zig_version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "${pv_dir}/build.zig.zon" | head -n 1)"
      if [ -n "$pv_v" ]; then
        valid_token "$pv_v" || err "Invalid minimum_zig_version in ${pv_dir}/build.zig.zon: '${pv_v}'"
        printf '%s\t%s\n' "$pv_v" "${pv_dir}/build.zig.zon"
        return 0
      fi
    fi
    [ "$pv_dir" != "/" ] || return 3
    pv_dir="$(dirname "$pv_dir")"
  done
}

# resolve_pin <message-when-missing>: sets PIN_VER / PIN_SRC or exits
resolve_pin() {
  rp_out="$(pinned_version)" && rp_rc=0 || rp_rc=$?
  if [ "$rp_rc" -eq 3 ]; then err "$1"; fi
  [ "$rp_rc" -eq 0 ] || exit 1
  PIN_VER="$(printf '%s' "$rp_out" | cut -f1)"
  PIN_SRC="$(printf '%s' "$rp_out" | cut -f2)"
  info "Using ${PIN_VER} from ${PIN_SRC}"
}

# ---------------------------------------------------------------- list

list_download() {
  load_index
  list="$(json_query list)"
  [ -n "$list" ] || err "Failed to parse the version index"
  printf '  %-12s %-14s %s\n' "VERSION" "VARIANT" "PLATFORM"
  printf '  %s\n' "$(repeat_char 78)"
  printf '%s\n' "$list" | awk -v div="$(repeat_char 78)" "$LIST_AWK"
}

list_system() {
  info "Zig installed in ${ZVC_ROOT}:"
  printf '  %-44s %s\n' "NAME" "PATH"
  printf '  %s\n' "$(repeat_char 78)"
  found=0
  active=""
  if [ -L "${ZVC_BIN_DIR}/zig" ]; then active="$(readlink "${ZVC_BIN_DIR}/zig" || true)"; fi
  for d in "$ZVC_ROOT"/zig-*; do
    [ -d "$d" ] || continue
    mark=""
    case "$active" in "${d}"/*) mark="  (default)" ;; esac
    printf '  %-44s %s%s\n' "${d##*/}" "$d" "$mark"
    found=1
  done
  [ "$found" -eq 1 ] || printf '  (none)\n'
}

cmd_list() {
  arg="${2:-system}"
  case "$arg" in
    download) list_download ;;
    system)   list_system ;;
    *) err "Invalid argument: $arg (use: download | system)" ;;
  esac
}

# ---------------------------------------------------------------- install

# _do_install <folder-name> <url> <sha256> <arch>
# Downloads into a staging dir, verifies the SHA-256 from the index, extracts,
# and only then moves the result into place (atomic: no half-installed folders).
_do_install() {
  di_name="$1"; di_url="$2"; di_sha="$3"; di_arch="$4"
  di_dest="${ZVC_ROOT}/${di_name}"

  if [ -d "$di_dest" ]; then
    case "$di_arch" in
      source|bootstrap)
        info "${di_name} is already installed at ${di_dest}"
        return 0
        ;;
      *)
        if [ -x "${di_dest}/zig" ]; then
          info "${di_name} is already installed at ${di_dest}"
          return 0
        fi
        info "${di_name} is incomplete (no zig binary), reinstalling ....."
        rm -rf "$di_dest"
        ;;
    esac
  fi

  case "$di_url" in
    *.tar.xz) ;;
    *) err "Unsupported archive type: ${di_url}" ;;
  esac
  case "$di_sha" in
    ""|*[!0-9A-Fa-f]*) err "The index has an invalid SHA-256 for ${di_name}" ;;
  esac
  [ "${#di_sha}" -eq 64 ] || err "The index has an invalid SHA-256 for ${di_name}"

  mkdir -p "$ZVC_ROOT"
  ZVC_STAGE="$(mktemp -d "${ZVC_ROOT}/.stage.XXXXXX")" || err "Cannot create a staging directory in ${ZVC_ROOT}"

  info "Downloading ${di_url} ....."
  fetch "$di_url" "${ZVC_STAGE}/pkg.tar.xz" || err "Download failed. Check your internet connection, or run: zvc -l download"

  info "Verifying SHA-256 ....."
  di_got="$(sha256_of "${ZVC_STAGE}/pkg.tar.xz")"
  [ -n "$di_got" ] || err "Could not compute the SHA-256 of the download"
  di_want="$(printf '%s' "$di_sha" | tr 'A-F' 'a-f')"
  [ "$di_got" = "$di_want" ] || err "Checksum mismatch for ${di_name} (expected ${di_want}, got ${di_got}). Nothing was installed."

  info "Extracting ....."
  mkdir "${ZVC_STAGE}/x"
  extract_xz "${ZVC_STAGE}/pkg.tar.xz" "${ZVC_STAGE}/x" || err "Extraction failed"

  set -- "${ZVC_STAGE}"/x/*
  if [ "$#" -eq 1 ] && [ -d "$1" ]; then di_src="$1"; else di_src="${ZVC_STAGE}/x"; fi

  [ ! -e "$di_dest" ] || err "${di_dest} already exists"
  mv "$di_src" "$di_dest"
  chmod 755 "$di_dest"

  case "$di_arch" in
    source|bootstrap) ;;
    *)
      if [ ! -x "${di_dest}/zig" ]; then
        rm -rf "$di_dest"
        err "The archive for ${di_name} has no zig binary"
      fi
      ;;
  esac

  info "Successfully installed ${di_name} to ${di_dest}"
}

cmd_install() {
  ver="${2:-}"
  arch="${3:-}"

  if [ -z "$ver" ]; then
    resolve_pin "Version is required. Example: zvc -i 0.16.0 (or put a .zigversion file in your project)"
    ver="$PIN_VER"
  fi
  valid_token "$ver" || err "Invalid version: '${ver}'"
  if [ -n "$arch" ]; then
    arch="$(canon_arch "$arch")" || err "Unknown arch/variant: '${arch}'"
  else
    arch="$(detect_arch)"
  fi
  os="$(detect_os)"

  need_write "$ZVC_ROOT"
  info "Variant : ${arch}"
  load_index

  case "$ver" in
    latest|stable)
      ver="$(latest_stable)"
      [ -n "$ver" ] || err "Could not determine the latest stable version from the index"
      info "Latest stable version: ${ver}"
      ;;
  esac

  case "$arch" in
    source)    keys="src" ;;
    bootstrap) keys="bootstrap" ;;
    arm)       keys="arm-${os} armv7a-${os}" ;;
    *)         keys="${arch}-${os}" ;;
  esac

  found=""
  for k in $keys; do
    res="$(json_query get "$ver" "$k")"
    if [ -n "$res" ]; then found="$res"; break; fi
  done
  [ -n "$found" ] || err "Version '${ver}' (${arch}) is not available for ${os}. Run: zvc -l download"

  url="$(printf '%s' "$found" | cut -f1)"
  sha="$(printf '%s' "$found" | cut -f2)"
  mver="$(printf '%s' "$found" | cut -f3)"

  if [ "$ver" = "master" ]; then
    [ -n "$mver" ] || err "Failed to get the master version from the index"
    valid_token "$mver" || err "Unexpected master version string: '${mver}'"
    fullver="$mver"
  else
    fullver="$ver"
  fi

  case "$arch" in
    source)    name="zig-source-${fullver}" ;;
    bootstrap) name="zig-bootstrap-${fullver}" ;;
    *)         name="zig-${arch}-${os}-${fullver}" ;;
  esac

  _do_install "$name" "$url" "$sha" "$arch"
}

# ---------------------------------------------------------------- remove

_do_remove() {
  rm_name="$1"
  case "$rm_name" in
    */*|*..*) err "Refusing to remove unexpected name: ${rm_name}" ;;
    zig-?*) ;;
    *) err "Refusing to remove unexpected name: ${rm_name}" ;;
  esac
  rm_dest="${ZVC_ROOT}/${rm_name}"

  if [ ! -d "$rm_dest" ]; then info "Skip ${rm_name} (not found)"; return 0; fi

  rm -rf "$rm_dest"
  info "Removed: ${rm_name}"

  # If the removed build was the active default, drop the dangling symlink.
  rm_link="${ZVC_BIN_DIR}/zig"
  if [ -L "$rm_link" ]; then
    rm_target="$(readlink "$rm_link" || true)"
    case "$rm_target" in
      "${rm_dest}"/*)
        if rm -f "$rm_link" 2>/dev/null; then
          info "Default symlink removed because it pointed to ${rm_name}"
        else
          info "Could not remove ${rm_link} (it points to the removed ${rm_name})"
        fi
        ;;
    esac
  fi
}

# remove_paths <label> <path>...   (paths are already glob-expanded)
remove_paths() {
  rp_label="$1"; shift
  rp_found=0
  for rp_d in "$@"; do
    if [ -d "$rp_d" ]; then rp_found=1; fi
  done
  [ "$rp_found" -eq 1 ] || err "No Zig matching '${rp_label}' found in ${ZVC_ROOT}"
  info "Removing ${rp_label} ....."
  for rp_d in "$@"; do
    [ -d "$rp_d" ] || continue
    _do_remove "${rp_d##*/}"
  done
}

cmd_remove() {
  ver="${2:-}"
  arg3="${3:-}"

  [ -n "$ver" ] || err "Version is required. Example: zvc -r 0.16.0 | all"
  [ -d "$ZVC_ROOT" ] || err "No Zig installed in ${ZVC_ROOT}"
  need_write "$ZVC_ROOT"
  os="$(detect_os)"

  # Case 1: remove everything
  if [ "$ver" = "all" ]; then
    [ -z "$arg3" ] || err "'all' does not take further arguments"
    remove_paths "all Zig in ${ZVC_ROOT}" "$ZVC_ROOT"/zig-*
    info "Done. All Zig removed."
    return 0
  fi

  # Case 2: remove <version> | master | source | bootstrap (all variants)
  if [ -z "$arg3" ]; then
    case "$ver" in
      master)
        remove_paths "all master (dev) builds" "$ZVC_ROOT"/zig-*-dev.*
        ;;
      source|src)
        remove_paths "all source variants" "$ZVC_ROOT"/zig-source-*
        ;;
      bootstrap)
        remove_paths "all bootstrap variants" "$ZVC_ROOT"/zig-bootstrap-*
        ;;
      *)
        valid_token "$ver" || err "Invalid version: '${ver}'"
        # exact match on the version suffix: '0.1' never matches '0.16.0'
        remove_paths "all variants of ${ver}" "$ZVC_ROOT"/zig-*-"${ver}"
        ;;
    esac
    info "Done."
    return 0
  fi

  # Case 3: remove <version> <arch>
  valid_token "$ver" || err "Invalid version: '${ver}'"
  arch="$(canon_arch "$arg3")" || err "Unknown arch/variant: '${arg3}'"

  if [ "$ver" = "master" ]; then
    case "$arch" in
      source|bootstrap) remove_paths "master ${arch}" "$ZVC_ROOT"/zig-"${arch}"-*-dev.* ;;
      *)                remove_paths "master ${arch}" "$ZVC_ROOT"/zig-"${arch}"-"${os}"-*-dev.* ;;
    esac
  else
    name="$(resolve_name "$ver" "$arch" "$os")"
    remove_paths "${ver} ${arch}" "${ZVC_ROOT}/${name}"
  fi
  info "Done."
}

# ---------------------------------------------------------------- use / set

# find_installed <version> <arch>: prints the folder name or exits with an error
find_installed() {
  fi_ver="$1"; fi_arch="$2"
  fi_os="$(detect_os)"
  fi_name="$(resolve_name "$fi_ver" "$fi_arch" "$fi_os")"
  if [ -z "$fi_name" ] || [ ! -d "${ZVC_ROOT}/${fi_name}" ]; then
    err "Zig ${fi_ver} (${fi_arch}) is not installed. Install: sudo zvc -i ${fi_ver} ${fi_arch}"
  fi
  printf '%s\n' "$fi_name"
}

# Use a version for the current session only.
#   zvc -u <ver> [arch] -- <zig args>   run zig of that version once
#   zvc -u <ver> [arch]                 print an 'export PATH=...' line; apply with:
#                                         eval "$(zvc -u <ver>)"
# (a script cannot modify the PATH of the shell that started it)
cmd_use() {
  shift
  ver=""
  hint=""
  if [ "$#" -gt 0 ] && [ "$1" != "--" ]; then
    ver="$1"
    hint=" $1"
    shift
  else
    resolve_pin "Version is required. Example: zvc -u 0.16.0 (or put a .zigversion file in your project)"
    ver="$PIN_VER"
  fi
  valid_token "$ver" || err "Invalid version: '${ver}'"

  arch=""
  if [ "$#" -gt 0 ] && [ "$1" != "--" ]; then
    arch="$(canon_arch "$1")" || err "Unknown arch/variant: '$1'"
    hint="${hint} $1"
    shift
  else
    arch="$(detect_arch)"
  fi

  have_dashdash=0
  if [ "${1:-}" = "--" ]; then have_dashdash=1; shift; fi

  ver="$(resolve_alias "$ver" "$arch")"
  name="$(find_installed "$ver" "$arch")"
  dest="${ZVC_ROOT}/${name}"

  case "$arch" in
    source|bootstrap)
      err "${name} has no zig binary: source/bootstrap are for building Zig itself (see ${dest})."
      ;;
  esac

  native="$(detect_arch)"
  [ "$arch" = "$native" ] || err "Cannot run a ${arch} binary on a ${native} machine"

  if [ "$have_dashdash" -eq 1 ]; then
    info "Using: ${name}"
    PATH="${dest}:${PATH}"
    export PATH
    exec "${dest}/zig" "$@"
  fi

  [ "$#" -eq 0 ] || err "Unexpected argument '$1'. To pass arguments to zig use: zvc -u ${ver} -- <args>"

  # shellcheck disable=SC2016  # $PATH must stay literal: the caller evals this line
  printf 'export PATH="%s:$PATH"\n' "$dest"
  if [ -t 1 ]; then
    info "Using: ${name}"
    info "A script cannot change your shell. To apply it, run:  eval \"\$(zvc -u${hint})\""
  fi
}

cmd_set() {
  ver="${2:-}"
  arch="${3:-}"

  [ -n "$ver" ] || err "Version is required. Example: zvc -s 0.16.0"
  valid_token "$ver" || err "Invalid version: '${ver}'"
  if [ -n "$arch" ]; then
    arch="$(canon_arch "$arch")" || err "Unknown arch/variant: '${arch}'"
  else
    arch="$(detect_arch)"
  fi

  case "$arch" in
    source|bootstrap) err "Cannot set source/bootstrap as the default zig (no zig binary)" ;;
  esac

  ver="$(resolve_alias "$ver" "$arch")"
  need_write "$ZVC_BIN_DIR"
  name="$(find_installed "$ver" "$arch")"
  dest="${ZVC_ROOT}/${name}"
  [ -x "${dest}/zig" ] || err "${name} has no zig binary. Reinstall: sudo zvc -r ${ver} ${arch} && sudo zvc -i ${ver} ${arch}"

  link="${ZVC_BIN_DIR}/zig"
  if [ -e "$link" ] && [ ! -L "$link" ]; then
    err "${link} exists and is not a symlink; refusing to overwrite it"
  fi

  mkdir -p "$ZVC_BIN_DIR"
  ln -sf "${dest}/zig" "$link"
  info "Default Zig now -> ${name}"
  info "Check: zig version   (run 'hash -r' if your shell still finds an old zig)"
}

cmd_disable() {
  link="${ZVC_BIN_DIR}/zig"

  if [ -L "$link" ]; then
    current="$(readlink "$link" || true)"
    case "$current" in
      "${ZVC_ROOT}"/*) ;;
      *) err "${link} is not managed by ZVC (points to ${current}); not touching it" ;;
    esac
    need_write "$ZVC_BIN_DIR"
    rm -f "$link"
    info "Default Zig removed (was: ${current})"
    info "Run 'sudo zvc -s <version> [arch]' to set a new default"
  elif [ -e "$link" ]; then
    err "${link} is not a ZVC symlink; not touching it"
  else
    info "No default Zig is currently set"
  fi
}

# ---------------------------------------------------------------- help

show_version() {
  printf '[ZVC] Version : %s\n' "$VERSION"
}

usage() {
  cat << EOF
ZVC - Zig Version Control, Simple Tools

Use:
  zvc -i, --install [<version>|latest] [arch]
    Install Zig. The arch is detected automatically if not given.
    The download is verified against the SHA-256 published in the Zig index.
      latest   : newest stable release in the index (alias: stable)
      (none)   : version from .zigversion / build.zig.zon of the current project
    Ex : sudo zvc -i 0.16.0
         sudo zvc -i latest
         sudo zvc -i                 (inside a project with .zigversion)
         sudo zvc -i 0.16.0 aarch64
         sudo zvc -i 0.16.0 source
         sudo zvc -i 0.16.0 bootstrap
         sudo zvc -i master

  zvc -l, --list [download|system]
    List Zig versions
      download  : versions/variants available on ziglang.org
      system    : versions installed on this machine (default)
      Ex: zvc -l download
          zvc -l system

  zvc -r, --remove all
    Remove ALL installed Zig.
    Ex: sudo zvc -r all

  zvc -r, --remove <version>
    Remove all variants of exactly that version (master/source/bootstrap allowed).
    Ex: sudo zvc -r 0.16.0
        sudo zvc -r master

  zvc -r, --remove <version> <arch>
    Remove one version + arch variant.
    Ex: sudo zvc -r 0.16.0 x86_64
        sudo zvc -r 0.16.0 source
        sudo zvc -r master x86_64

  zvc -u, --use [<version>|latest] [arch] [-- <zig args>]
    Use a version for the current session only. Without a version, the project
    pin (.zigversion / build.zig.zon) is used; 'latest' = newest installed stable.
      With '--'    : run that zig once
                     Ex: zvc -u 0.16.0 -- build
                         zvc -u master -- version
      Without '--' : print an 'export PATH=...' line, apply it with eval
                     Ex: eval "\$(zvc -u 0.16.0)"

  zvc -s, --set <version|latest> [arch]
    Set a Zig as the system default (${ZVC_BIN_DIR}/zig)
    'latest' = newest installed stable version.
    Ex : sudo zvc -s 0.16.0
         sudo zvc -s latest
         sudo zvc -s master

  zvc -d, --disable
    Remove the default zig symlink (only if ZVC created it)
    Ex : sudo zvc -d

Flag:
  -h, --help      Displays Help
  -v, --version   Displays Version

Project pin (searched from the current folder upwards):
  .zigversion                          a file with one line, e.g. 0.16.0
  build.zig.zon  .minimum_zig_version  used when there is no .zigversion

Environment:
  ZVC_ROOT        install root                (default: /opt/zvc)
  ZVC_BIN_DIR     default zig symlink dir     (default: /usr/local/bin)
  ZVC_INDEX_URL   Zig download index URL
EOF
}

main() {
  if [ "$#" -eq 0 ]; then usage; exit 0; fi
  case "$1" in
    -i|--install) cmd_install "$@" ;;
    -l|--list)    cmd_list    "$@" ;;
    -r|--remove)  cmd_remove  "$@" ;;
    -u|--use)     cmd_use     "$@" ;;
    -s|--set)     cmd_set     "$@" ;;
    -d|--disable) cmd_disable "$@" ;;
    -h|--help)    usage ;;
    -v|--version) show_version ;;
    *) err "Unknown argument: '$1' (try: zvc -h)" ;;
  esac
}

main "$@"
