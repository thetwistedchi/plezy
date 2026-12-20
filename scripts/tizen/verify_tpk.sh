#!/usr/bin/env bash
# Static checks on a built TPK against the rootstrap it targets.
#
#   scripts/tizen/verify_tpk.sh <tpk> <rootstrap-dir>
#
# Fails when a bundled library needs a newer glibc than the target's, when
# SQLite is bundled instead of loaded from the TV, or when the TV has no
# libsqlite3.so.0.
set -euo pipefail

TPK="$1"
ROOTSTRAP="$2"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$TPK" -d "$WORK"

glibc_max() { strings "$1" | grep -oE 'GLIBC_[0-9]+\.[0-9]+' | sed 's/GLIBC_//' | sort -uV | tail -n1; }

TARGET_LIBC="$(ls "$ROOTSTRAP"/lib/libc-*.so 2>/dev/null | sed -E 's/.*libc-([0-9.]+)\.so/\1/' | head -n1 || true)"
if [[ -z "$TARGET_LIBC" ]]; then
  TARGET_LIBC="$(glibc_max "$ROOTSTRAP/lib/libc.so.6")"
fi
echo "Target glibc: $TARGET_LIBC"

status=0
for so in "$WORK"/lib/*.so*; do
  need="$(glibc_max "$so" || true)"
  [[ -z "$need" ]] && continue
  if [[ "$(printf '%s\n%s\n' "$need" "$TARGET_LIBC" | sort -V | tail -n1)" != "$TARGET_LIBC" ]]; then
    echo "FAIL: $(basename "$so") needs GLIBC_$need" >&2
    status=1
  fi
done

if [[ -e "$WORK/lib/libsqlite3.so" ]]; then
  echo "FAIL: libsqlite3.so is bundled; expected the TV's system library" >&2
  status=1
fi
if ! grep -q '/usr/lib/libsqlite3.so.0' "$WORK/res/flutter_assets/NativeAssetsManifest.json"; then
  echo "FAIL: NativeAssetsManifest does not point sqlite3 at /usr/lib/libsqlite3.so.0" >&2
  cat "$WORK/res/flutter_assets/NativeAssetsManifest.json" >&2
  status=1
fi
SYS_SQLITE="$(ls "$ROOTSTRAP"/usr/lib/libsqlite3.so.0* 2>/dev/null | head -n1 || true)"
if [[ -z "$SYS_SQLITE" ]]; then
  echo "FAIL: rootstrap has no usr/lib/libsqlite3.so.0" >&2
  status=1
else
  echo "System SQLite: $(basename "$(readlink -f "$SYS_SQLITE")")"
fi

grep -o 'api-version="[0-9.]*"' "$WORK/tizen-manifest.xml"
[[ $status -eq 0 ]] && echo "TPK checks passed"
exit $status
