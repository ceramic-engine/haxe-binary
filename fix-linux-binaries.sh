#!/bin/bash
#
# Point the bundled Linux binaries at their own libneko instead of relying on
# a system-wide copy.
#
# Run this after every Haxe/Neko update. Requires patchelf, which happily
# edits ELF files from any host OS:
#
#   brew install patchelf     # macOS
#   apt install patchelf      # Debian/Ubuntu
#
#   ./fix-linux-binaries.sh
#
# See ./fix-mac-binaries.sh for the macOS counterpart (rpaths + code signing).
#
# Upstream ships haxelib-bin with NO RUNPATH at all, so it can only find
# libneko.so.2 if one happens to be installed system-wide. The neko tools
# next to it are built correctly ($ORIGIN first), so only haxelib-bin is
# normally affected -- but this script checks everything.
#
# The wrapper scripts also export LD_LIBRARY_PATH, which covers the same
# problem at run time. Both are kept on purpose: the RUNPATH makes the binary
# correct on its own, the wrapper keeps things working if someone hands out
# the binaries without them.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v patchelf >/dev/null; then
  echo "error: patchelf not found (brew install patchelf / apt install patchelf)" >&2
  exit 1
fi

# Relative path from a binary's directory up to its platform's neko dir,
# e.g. "<platform>/haxe" -> "../neko". Pure bash, so this runs the same on a
# bare Linux box and on macOS. Kept in sync with fix-mac-binaries.sh.
rel_to_neko() {
  local bindir="$1" platform="$2" sub up rest
  [ "$bindir" = "$platform" ] && { printf 'neko'; return; }
  sub="${bindir#"$platform"/}"
  [ "$sub" = "neko" ] && { printf '.'; return; }
  up=""
  rest="$sub"
  while [ -n "$rest" ]; do
    up="../$up"
    case "$rest" in */*) rest="${rest%/*}";; *) rest="";; esac
  done
  printf '%s' "${up}neko"
}

is_elf() {
  [ "$(LC_ALL=C head -c 4 "$1" 2>/dev/null | LC_ALL=C od -An -tx1 | tr -d ' \n')" = "7f454c46" ]
}

changed=0
for platform in "$ROOT"/linux-*; do
  [ -d "$platform" ] || continue
  neko_dir="$platform/neko"
  [ -d "$neko_dir" ] || { echo "skip $(basename "$platform"): no neko dir"; continue; }

  while IFS= read -r bin; do
    # ELF only, and only things that actually link against libneko.
    is_elf "$bin" || continue
    patchelf --print-needed "$bin" 2>/dev/null | grep -q '^libneko' || continue

    rel="$(rel_to_neko "$(dirname "$bin")" "$platform")"
    want='$ORIGIN'
    [ "$rel" != "." ] && want="\$ORIGIN/$rel"

    have="$(patchelf --print-rpath "$bin" 2>/dev/null || true)"

    # Already good if our path is the FIRST entry (order decides who wins).
    case "$have" in
      "$want"|"$want":*) echo "    ok      ${bin#$ROOT/}  ($have)"; continue;;
    esac

    if [ -n "$have" ]; then
      patchelf --set-rpath "$want:$have" "$bin"
      echo "    fixed   ${bin#$ROOT/}  ($have -> $want:$have)"
    else
      patchelf --set-rpath "$want" "$bin"
      echo "    fixed   ${bin#$ROOT/}  (none -> $want)"
    fi
    changed=$((changed+1))
  done < <(find "$platform" -type f | sort)
done

echo "==> $changed binaries changed"

echo "==> verifying"
for platform in "$ROOT"/linux-*; do
  [ -d "$platform" ] || continue
  while IFS= read -r bin; do
    is_elf "$bin" || continue
    patchelf --print-needed "$bin" 2>/dev/null | grep -q '^libneko' || continue
    rp="$(patchelf --print-rpath "$bin")"
    case "$rp" in
      '$ORIGIN'*) ;;
      *) echo "    FAILED  ${bin#$ROOT/}: rpath does not start with \$ORIGIN ($rp)" >&2; exit 1;;
    esac
  done < <(find "$platform" -type f | sort)
done
echo "==> ok"
