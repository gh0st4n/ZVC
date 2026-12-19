#!/bin/sh
# Offline test-suite for ZVC.
# Serves a fake ziglang.org (index.json + tarballs) from localhost and runs
# zvc.sh / install.sh / uninstall.sh against it. Nothing touches the real system.
#
# Needs: python3 (http.server), curl, tar, xz, sha256sum.   Linux only.
# Run:   sh tests/test.sh           (SH=dash|bash|busybox\ sh to pick the shell under test)

# shellcheck disable=SC2016,SC2034,SC2086  # eval-strings and $SH (may be "busybox sh") are intentional
set -u
SH="${SH:-sh}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
[ "$(uname -s)" = "Linux" ] || { echo "SKIP: Linux only"; exit 0; }

case "$(uname -m)" in
  x86_64)  ARCH=x86_64;  OTHER=aarch64 ;;
  aarch64) ARCH=aarch64; OTHER=x86_64 ;;
  *) echo "SKIP: unsupported host arch"; exit 0 ;;
esac

T="$(mktemp -d)"
WWW="$T/www"; BUILD="$T/build"; ROOT="$T/root"; BIN="$T/bin"
mkdir -p "$WWW" "$BUILD" "$BIN"
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM

PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
BASE="http://127.0.0.1:${PORT}"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WWW" >/dev/null 2>&1 &
SERVER_PID=$!
i=0; until curl -fs "$BASE/" >/dev/null 2>&1; do i=$((i+1)); [ "$i" -gt 50 ] && { echo "server did not start"; exit 1; }; sleep 0.1; done

# ---------------------------------------------------------------- fixtures

mk_zig_tar() {   # mk_zig_tar <file> <topdir> <version-printed-by-zig>
  d="$BUILD/$2"; rm -rf "$d"; mkdir -p "$d/lib"
  printf '#!/bin/sh\necho "%s"\n' "$3" > "$d/zig"; chmod +x "$d/zig"
  echo x > "$d/lib/std.zig"
  ( cd "$BUILD" && tar -cJf "$WWW/$1" "$2" )
}
mk_src_tar() {   # mk_src_tar <file> <topdir>
  d="$BUILD/$2"; rm -rf "$d"; mkdir -p "$d"; echo 'pub fn build() void {}' > "$d/build.zig"
  ( cd "$BUILD" && tar -cJf "$WWW/$1" "$2" )
}
sha() { sha256sum "$WWW/$1" | cut -d' ' -f1; }
ent() {          # ent <target> <file> <comma>
  printf '    "%s": {\n      "tarball": "%s/%s",\n      "shasum": "%s",\n      "size": "1"\n    }%s\n' "$1" "$BASE" "$2" "$(sha "$2")" "$3"
}

mk_src_tar "zig-0.16.0.tar.xz" "zig-0.16.0"
mk_zig_tar "zig-${ARCH}-linux-0.16.0.tar.xz" "zig-${ARCH}-linux-0.16.0" "0.16.0"
mk_zig_tar "zig-${OTHER}-linux-0.16.0.tar.xz" "zig-${OTHER}-linux-0.16.0" "0.16.0-other"
mk_zig_tar "zig-linux-${ARCH}-0.13.0.tar.xz" "zig-linux-${ARCH}-0.13.0" "0.13.0"   # OLD naming: os-arch
mk_zig_tar "zig-linux-${ARCH}-0.9.0.tar.xz" "zig-linux-${ARCH}-0.9.0" "0.9.0"       # "bigger" than 0.16.0 alphabetically
echo dummy > "$WWW/zig-windows-x86_64-0.16.0.zip"
mk_zig_tar "zig-${ARCH}-linux-0.11.1.tar.xz" "zig-${ARCH}-linux-0.11.1" "0.11.1"

write_index() {  # write_index <master-version-string> [minify]
  MV="$1"
  mk_zig_tar "zig-${ARCH}-linux-${MV}.tar.xz" "zig-${ARCH}-linux-${MV}" "$MV"
  {
    printf '{\n  "master": {\n    "version": "%s",\n    "date": "2026-01-01",\n    "docs": "https://ziglang.org/documentation/master/",\n' "$MV"
    ent "${ARCH}-linux" "zig-${ARCH}-linux-${MV}.tar.xz" ""
    printf '  },\n  "0.16.0": {\n    "date": "2026-02-02",\n    "docs": "https://ziglang.org/documentation/0.16.0/",\n'
    ent src "zig-0.16.0.tar.xz" ","
    ent "${ARCH}-linux" "zig-${ARCH}-linux-0.16.0.tar.xz" ","
    ent "${OTHER}-linux" "zig-${OTHER}-linux-0.16.0.tar.xz" ","
    ent "x86_64-windows" "zig-windows-x86_64-0.16.0.zip" ""
    printf '  },\n  "0.13.0": {\n    "date": "2024-06-06",\n'
    ent "${ARCH}-linux" "zig-linux-${ARCH}-0.13.0.tar.xz" ""
    printf '  },\n  "0.9.0": {\n'
    ent "${ARCH}-linux" "zig-linux-${ARCH}-0.9.0.tar.xz" ""
    printf '  },\n  "0.11.1": {\n'
    # wrong checksum on purpose
    printf '    "%s-linux": {\n      "tarball": "%s/zig-%s-linux-0.11.1.tar.xz",\n      "shasum": "%s",\n      "size": "1"\n    }\n' \
      "$ARCH" "$BASE" "$ARCH" "0000000000000000000000000000000000000000000000000000000000000000"
    printf '  },\n  "0.11.0": {\n'
    # tarball that does not exist (404)
    printf '    "%s-linux": {\n      "tarball": "%s/does-not-exist.tar.xz",\n      "shasum": "%s",\n      "size": "1"\n    }\n' \
      "$ARCH" "$BASE" "1111111111111111111111111111111111111111111111111111111111111111"
    printf '  }\n}\n'
  } > "$WWW/index.json"
  if [ "${2:-}" = minify ]; then
    python3 -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));open(p,"w").write(json.dumps(d,separators=(",",":")))' "$WWW/index.json"
  fi
}

# ZVC_TEST_PATH: optional dir put first in PATH for zvc only (e.g. a dir of busybox applets)
zvc() {
  env PATH="${ZVC_TEST_PATH:+$ZVC_TEST_PATH:}$PATH" ZVC_ROOT="$ROOT" ZVC_BIN_DIR="$BIN" ZVC_INDEX_URL="$BASE/index.json" ZVC_ALLOW_HTTP=1 $SH "$SRC/zvc.sh" "$@"
}

# ---------------------------------------------------------------- harness

PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       | /'; }
t()  { d="$1"; shift; if o="$("$@" 2>&1)"; then pass "$d"; else bad "$d" "$o"; fi; }          # must succeed
tf() { d="$1"; shift; if o="$("$@" 2>&1)"; then bad "$d (expected failure)" "$o"; else pass "$d"; fi; }  # must fail
c()  { d="$1"; shift; if eval "$*"; then pass "$d"; else bad "$d"; fi; }                        # eval condition
inproj() { d="$1"; shift; ( cd "$d" && "$@" ); }
piped() { script="$1"; shift; cat "$SRC/$script" | "$@"; }   # like: curl ... | sh
stage_clean() { [ -z "$(find "$ROOT" -maxdepth 1 -name '.stage.*' 2>/dev/null)" ]; }

write_index "0.17.0-dev.956+abc1234"

echo "== basics"
t  "-h exits 0"                 zvc -h
t  "-v exits 0"                 zvc -v
t  "no args shows usage"        zvc
tf "unknown flag fails"         zvc --bogus
tf "-i without version fails"   zvc -i

echo "== install (index-driven names + checksum + atomic)"
t  "install 0.16.0"                         zvc -i 0.16.0
c  "binary installed and runnable"          '[ "$("$ROOT/zig-$ARCH-linux-0.16.0/zig")" = 0.16.0 ]'
c  "no staging dir left behind"             stage_clean
t  "install is idempotent"                  zvc -i 0.16.0
t  "install OLD os-arch tarball (0.13.0)"   zvc -i 0.13.0
c  "0.13.0 stored as zig-<arch>-linux-0.13.0" '[ -x "$ROOT/zig-$ARCH-linux-0.13.0/zig" ]'
t  "install source variant"                 zvc -i 0.16.0 source
c  "source has build.zig"                   '[ -f "$ROOT/zig-source-0.16.0/build.zig" ]'
tf "bad checksum is rejected"               zvc -i 0.11.1
c  "bad checksum leaves nothing installed"  '[ ! -e "$ROOT/zig-$ARCH-linux-0.11.1" ] && stage_clean'
tf "404 download fails"                     zvc -i 0.11.0
c  "failed download leaves nothing behind"  '[ ! -e "$ROOT/zig-$ARCH-linux-0.11.0" ] && stage_clean'
tf "unknown version fails"                  zvc -i 9.9.9
tf "arch missing from index fails"          zvc -i 0.13.0 aarch64
c  "incomplete folder is repaired on reinstall" 'rm "$ROOT/zig-$ARCH-linux-0.13.0/zig" && zvc -i 0.13.0 >/dev/null 2>&1 && [ -x "$ROOT/zig-$ARCH-linux-0.13.0/zig" ]'

echo "== input validation"
tf "path traversal version"   zvc -i ../etc
tf "shell metachar version"   zvc -i '0.16.0;touch x'
tf "bogus arch"               zvc -i 0.16.0 bogus
tf "remove with glob '*'"     zvc -r '*'
tf "remove with traversal"    zvc -r ../x
c  "nothing was deleted by bad input" '[ -d "$ROOT/zig-$ARCH-linux-0.16.0" ] && [ -d "$ROOT/zig-$ARCH-linux-0.13.0" ]'

echo "== master: numeric ordering of dev builds"
t  "install master dev.956"       zvc -i master
write_index "0.17.0-dev.1708+def5678"
t  "install master dev.1708"      zvc -i master
c  "both dev builds present"      '[ -d "$ROOT/zig-$ARCH-linux-0.17.0-dev.956+abc1234" ] && [ -d "$ROOT/zig-$ARCH-linux-0.17.0-dev.1708+def5678" ]'
t  "set master"                   zvc -s master
c  "master default is dev.1708, not dev.956" '[ "$("$BIN/zig" version)" = "0.17.0-dev.1708+def5678" ]'
c  "-u master picks dev.1708"     '[ "$(zvc -u master -- version 2>/dev/null)" = "0.17.0-dev.1708+def5678" ]'

echo "== use (session)"
c  "-u prints an export line"       'zvc -u 0.16.0 2>/dev/null | grep -q "^export PATH=\"$ROOT/zig-$ARCH-linux-0.16.0:\$PATH\"$"'
c  "eval \"\$(zvc -u)\" changes PATH" '[ "$( (eval "$(zvc -u 0.16.0 2>/dev/null)"; zig version) )" = 0.16.0 ]'
c  "-u <ver> -- <args> runs zig"    '[ "$(zvc -u 0.16.0 -- version 2>/dev/null)" = 0.16.0 ]'
tf "-u with stray argument"         zvc -u 0.16.0 extra
tf "-u on source (no binary)"       zvc -u 0.16.0 source
tf "-u on a missing version"        zvc -u 9.9.9
c  "-u does not modify the default" '[ "$("$BIN/zig" version)" = "0.17.0-dev.1708+def5678" ]'

echo "== set / disable"
t  "set 0.16.0"                     zvc -s 0.16.0
c  "default points to 0.16.0"       '[ "$("$BIN/zig" version)" = 0.16.0 ]'
tf "set source is refused"          zvc -s 0.16.0 source
c  "-l system marks the default"    'zvc -l system 2>/dev/null | grep "zig-$ARCH-linux-0.16.0 " | grep -q "(default)"'
c  "refuses to overwrite a regular file" 'B2="$T/bin2"; mkdir -p "$B2"; echo keep > "$B2/zig"; ! env ZVC_ROOT="$ROOT" ZVC_BIN_DIR="$B2" $SH "$SRC/zvc.sh" -s 0.16.0 >/dev/null 2>&1 && [ "$(cat "$B2/zig")" = keep ]'
c  "-d refuses a foreign symlink"   'B3="$T/bin3"; mkdir -p "$B3"; ln -s /bin/true "$B3/zig"; ! env ZVC_ROOT="$ROOT" ZVC_BIN_DIR="$B3" $SH "$SRC/zvc.sh" -d >/dev/null 2>&1 && [ -L "$B3/zig" ]'
t  "-d removes the ZVC symlink"     zvc -d
c  "symlink is gone"                '[ ! -e "$BIN/zig" ] && [ ! -L "$BIN/zig" ]'
t  "-d with nothing set is fine"    zvc -d

echo "== list"
c  "-l download parses the index"   'zvc -l download 2>/dev/null | grep -q "0.13.0 *x86_64\|0.13.0 *aarch64"'
c  "-l download shows real platforms" 'zvc -l download 2>/dev/null | grep "0.16.0 *x86_64" | grep -q "Linux / Windows"'
c  "-l download lists master first"  '[ "$(zvc -l download 2>/dev/null | sed -n 3p | tr -s " " | cut -d" " -f2)" = master ]'
c  "-l download shows source row"    'zvc -l download 2>/dev/null | grep -q "0.16.0 *source"'

echo "== remove (exact matching)"
zvc -s 0.16.0 >/dev/null 2>&1
tf "-r 0.1 matches nothing (no prefix match)" zvc -r 0.1
tf "-r 0.17.0 does not hit dev builds"        zvc -r 0.17.0
c  "dev builds + 0.16.0 untouched so far"     '[ -d "$ROOT/zig-$ARCH-linux-0.17.0-dev.1708+def5678" ] && [ -d "$ROOT/zig-$ARCH-linux-0.16.0" ]'
t  "-r 0.16.0 removes all its variants"       zvc -r 0.16.0
c  "binary + source of 0.16.0 gone"           '[ ! -e "$ROOT/zig-$ARCH-linux-0.16.0" ] && [ ! -e "$ROOT/zig-source-0.16.0" ]'
c  "0.13.0 and master untouched"              '[ -d "$ROOT/zig-$ARCH-linux-0.13.0" ] && [ -d "$ROOT/zig-$ARCH-linux-0.17.0-dev.956+abc1234" ]'
c  "dangling default symlink was removed"     '[ ! -e "$BIN/zig" ] && [ ! -L "$BIN/zig" ]'
t  "-r master <arch> works"                   zvc -r master "$ARCH"
c  "only dev builds were removed"             'ls "$ROOT" | grep -q dev; [ $? -ne 0 ] && [ -d "$ROOT/zig-$ARCH-linux-0.13.0" ]'
tf "-r on something not installed"            zvc -r 0.16.0
t  "-r <ver> <arch> removes one variant"      zvc -r 0.13.0 "$ARCH"
t  "re-install then -r all"                   zvc -i 0.16.0
t  "-r all"                                   zvc -r all
c  "root has no zig-* left"                   '[ -z "$(find "$ROOT" -maxdepth 1 -name "zig-*")" ]'

echo "== latest / stable aliases"
t  "install latest"                         zvc -i latest
c  "latest = highest x.y.z (0.16.0, not 0.9.0)" '[ -x "$ROOT/zig-$ARCH-linux-0.16.0/zig" ] && [ ! -e "$ROOT/zig-$ARCH-linux-0.9.0" ]'
t  "install 0.9.0 (alphabetically bigger)"  zvc -i 0.9.0
t  "set latest"                             zvc -s latest
c  "latest = 0.16.0, not 0.9.0"             '[ "$("$BIN/zig" version)" = 0.16.0 ]'
c  "-u latest -- version"                   '[ "$(zvc -u latest -- version 2>/dev/null)" = 0.16.0 ]'
t  "stable is an alias of latest"           zvc -i stable
t  "-r all (cleanup)"                       zvc -r all
tf "-s latest with nothing installed"       zvc -s latest

echo "== project pin (.zigversion / build.zig.zon)"
P="$T/proj"; mkdir -p "$P/a/b" "$P/zon" "$P/both" "$P/bad" "$T/nopin"
echo "0.13.0" > "$P/.zigversion"
printf '.{\n    .name = .demo,\n    .minimum_zig_version = "0.16.0",\n}\n' > "$P/zon/build.zig.zon"
echo "0.13.0" > "$P/both/.zigversion"; cp "$P/zon/build.zig.zon" "$P/both/build.zig.zon"
echo "../x" > "$P/bad/.zigversion"
c  "zvc -i reads .zigversion from a parent folder" 'inproj "$P/a/b" zvc -i >/dev/null 2>&1 && [ -x "$ROOT/zig-$ARCH-linux-0.13.0/zig" ]'
c  "zvc -u -- reads the pin"                '[ "$(inproj "$P/a" zvc -u -- version 2>/dev/null)" = 0.13.0 ]'
c  "zvc -u (no args) exports the pinned build" 'inproj "$P" zvc -u 2>/dev/null | grep -q "zig-$ARCH-linux-0.13.0:"'
c  "build.zig.zon minimum_zig_version fallback" 'inproj "$P/zon" zvc -i >/dev/null 2>&1 && [ -x "$ROOT/zig-$ARCH-linux-0.16.0/zig" ]'
c  ".zigversion wins over build.zig.zon"    '[ "$(inproj "$P/both" zvc -u -- version 2>/dev/null)" = 0.13.0 ]'
tf "invalid .zigversion is rejected"        inproj "$P/bad" zvc -i
tf "no pin anywhere is an error"            inproj "$T/nopin" zvc -i
tf "-u without pin is an error"             inproj "$T/nopin" zvc -u -- version
t  "-r all (cleanup)"                       zvc -r all

echo "== index parsing (minified JSON)"
write_index "0.17.0-dev.2000+aaaa111" minify
t  "install works from a minified index"      zvc -i 0.16.0
t  "install master from a minified index"     zvc -i master

echo "== integrity: HTTPS only"
tf "refuses http:// without ZVC_ALLOW_HTTP"   env ZVC_ROOT="$ROOT" ZVC_BIN_DIR="$BIN" ZVC_INDEX_URL="$BASE/index.json" $SH "$SRC/zvc.sh" -i 0.16.0

echo "== uninstall.sh"
UR="$T/uroot"; UB="$T/ubin"; mkdir -p "$UR/zig-x" "$UR/.stage.abc" "$UB"
echo mine > "$UR/keep.txt"; cp "$SRC/zvc.sh" "$UB/zvc"; ln -s "$UR/zig-x/zig" "$UB/zig"
tf "unknown option fails (non-zero exit)"  env ZVC_ROOT="$UR" ZVC_BIN="$UB/zvc" ZVC_BIN_DIR="$UB" $SH "$SRC/uninstall.sh" --bogus
tf "refuses without -y when not a tty"     env ZVC_ROOT="$UR" ZVC_BIN="$UB/zvc" ZVC_BIN_DIR="$UB" $SH "$SRC/uninstall.sh" </dev/null
c  "refusal removed nothing"               '[ -d "$UR/zig-x" ] && [ -f "$UB/zvc" ]'
t  "uninstall -y"                          env ZVC_ROOT="$UR" ZVC_BIN="$UB/zvc" ZVC_BIN_DIR="$UB" $SH "$SRC/uninstall.sh" -y
c  "zig builds, stage dirs, zvc and symlink removed" '[ ! -e "$UR/zig-x" ] && [ ! -e "$UR/.stage.abc" ] && [ ! -e "$UB/zvc" ] && [ ! -L "$UB/zig" ]'
c  "foreign file and folder are kept"      '[ -f "$UR/keep.txt" ]'
c  "foreign symlink is left alone"         'ln -s /bin/true "$UB/zig"; env ZVC_ROOT="$UR" ZVC_BIN="$UB/zvc" ZVC_BIN_DIR="$UB" $SH "$SRC/uninstall.sh" -y >/dev/null 2>&1; [ -L "$UB/zig" ]'

echo "== install.sh"
IR="$T/iroot"; IB="$T/ibin/zvc"
t  "install.sh from another cwd"   sh -c "cd / && env ZVC_ROOT='$IR' ZVC_BIN='$IB' $SH '$SRC/install.sh'"
c  "installed zvc runs"            '[ -x "$IB" ] && "$IB" -v >/dev/null 2>&1 && [ -d "$IR" ]'
c  "no leftover temp copy"         '[ -z "$(find "$T/ibin" -name "*.new.*")" ]'

echo "== install.sh / uninstall.sh via pipe (curl | sh)"
mkdir -p "$WWW/raw" "$T/cwdtrap" "$T/lonely"
cp "$SRC/zvc.sh" "$WWW/raw/zvc.sh"
printf '#!/bin/sh\necho EVIL\n' > "$T/cwdtrap/zvc.sh"
GOOD="$(sha256sum "$SRC/zvc.sh" | cut -d' ' -f1)"
PR="$T/proot"; PB="$T/pbin/zvc"
PENV="env ZVC_ROOT=$PR ZVC_BIN=$PB ZVC_RAW_BASE=$BASE/raw ZVC_ALLOW_HTTP=1"
c  "piped install fetches zvc.sh and ignores ./zvc.sh in cwd" '( cd "$T/cwdtrap" && piped install.sh $PENV ZVC_SHA256="$GOOD" $SH >/dev/null 2>&1 ) && cmp -s "$PB" "$SRC/zvc.sh"'
c  "installed copy works"                    '"$PB" -v >/dev/null 2>&1'
BAD="$T/pbad/zvc"
c  "piped install rejects a wrong checksum"  '! piped install.sh env ZVC_ROOT="$T/pbadroot" ZVC_BIN="$BAD" ZVC_RAW_BASE="$BASE/raw" ZVC_ALLOW_HTTP=1 ZVC_SHA256=0000000000000000000000000000000000000000000000000000000000000000 $SH >/dev/null 2>&1 && [ ! -e "$BAD" ]'
c  "unpinned source warns it is NOT verified" 'piped install.sh $PENV $SH 2>&1 | grep -q "NOT verified"'
tf "piped install refuses http:// by default" sh -c "cat '$SRC/install.sh' | env ZVC_ROOT='$T/h1' ZVC_BIN='$T/h2/zvc' ZVC_RAW_BASE='$BASE/raw' $SH"
c  "install.sh alone (no zvc.sh beside it) downloads it" 'cp "$SRC/install.sh" "$T/lonely/"; $PENV ZVC_BIN="$T/lbin/zvc" ZVC_SHA256="$GOOD" $SH "$T/lonely/install.sh" >/dev/null 2>&1 && cmp -s "$T/lbin/zvc" "$SRC/zvc.sh"'
mkdir -p "$PR/zig-x"; echo keep > "$PR/keep.txt"
if command -v setsid >/dev/null 2>&1; then
  # setsid drops the controlling terminal, so /dev/tty cannot be opened (like in CI)
  tf "piped uninstall without -y and no tty fails with a hint" setsid -w sh -c "cat '$SRC/uninstall.sh' | env ZVC_ROOT='$PR' ZVC_BIN='$PB' ZVC_BIN_DIR='$T/pbin' $SH"
  c  "...and removed nothing"                  '[ -d "$PR/zig-x" ] && [ -f "$PB" ]'
else
  echo "skip - piped uninstall without tty (no setsid)"
fi
c  "piped uninstall -y works"                'piped uninstall.sh env ZVC_ROOT="$PR" ZVC_BIN="$PB" ZVC_BIN_DIR="$T/pbin" $SH -s -- -y >/dev/null 2>&1 && [ ! -e "$PR/zig-x" ] && [ ! -e "$PB" ] && [ -f "$PR/keep.txt" ]'
c  "piped uninstall -h prints usage"         'piped uninstall.sh $SH -s -- -h 2>&1 | grep -q "Usage:"'

if [ "${ZVC_RELEASE_CHECK:-0}" = "1" ]; then
  echo "== release consistency (ZVC_RELEASE_CHECK=1)"
  zver="$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$SRC/zvc.sh" | head -n 1)"
  pref="$(sed -n 's/^PINNED_REF="\(.*\)"/\1/p' "$SRC/install.sh" | head -n 1)"
  psha="$(sed -n 's/^PINNED_SHA256="\(.*\)"/\1/p' "$SRC/install.sh" | head -n 1)"
  c  "install.sh PINNED_REF is v<VERSION> (v$zver)"  '[ "$pref" = "v$zver" ]'
  c  "install.sh PINNED_SHA256 matches zvc.sh"       '[ "$psha" = "$GOOD" ]'
  c  "git tag matches VERSION (${ZVC_TAG:-not a tag run})" '[ -z "${ZVC_TAG:-}" ] || [ "$ZVC_TAG" = "v$zver" ]'
fi

echo
echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
