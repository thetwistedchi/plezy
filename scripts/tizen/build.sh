#!/usr/bin/env bash
# Build the Samsung Tizen TV package (.tpk).
#
#   scripts/tizen/build.sh [api-version] [security-profile]
#
# api-version must match the TV's Tizen version family:
#   6.0  -> 2021 TVs          (Tizen 6.0)         [default]
#   6.5  -> 2022 - 2025 TVs   (Tizen 6.5 - 9.0)
#   10.0 -> 2026 TVs          (Tizen 10.0)
#
# Requires flutter-tizen on PATH, a Tizen SDK with the matching
# NativeAppDevelopment-CLI rootstrap, the .NET SDK, and a certificate profile.
set -euo pipefail

API_VERSION="${1:-6.0}"
SECURITY_PROFILE="${2:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST="$ROOT/tizen/tizen-manifest.xml"

case "$API_VERSION" in
  6.0|6.5|7.0|8.0|9.0|10.0) ;;
  *) echo "Unsupported api-version: $API_VERSION" >&2; exit 2 ;;
esac

# The fork's own version. A Tizen manifest takes three numbers, so a four-part
# version such as 1.5.1.1 becomes 1.5.101 there (third * 100 + fourth).
APP_VERSION="$(sed -n "s/^const String retrowaveVersion = '\([0-9.]*\)';.*/\1/p" "$ROOT/lib/retrowave_version.dart")"
[[ -n "$APP_VERSION" ]] || { echo "No version found in lib/retrowave_version.dart" >&2; exit 2; }
IFS=. read -r V1 V2 V3 V4 <<< "$APP_VERSION"
TIZEN_VERSION="${V1}.${V2:-0}.$(( ${V3:-0} * 100 + ${V4:-0} ))"

PUBSPEC="$ROOT/pubspec.yaml"
cp "$MANIFEST" "$MANIFEST.orig"
cp "$PUBSPEC" "$PUBSPEC.orig"
trap 'mv "$MANIFEST.orig" "$MANIFEST"; mv "$PUBSPEC.orig" "$PUBSPEC"' EXIT

# sqlite3's build hook would otherwise bundle its prebuilt linux-arm library,
# which needs glibc 2.34 - newer than Tizen 6.x TVs ship. Load the TV's own
# libsqlite3 instead. Applied only for this build so other platforms keep the
# bundled library.
if ! grep -q '^hooks:' "$PUBSPEC"; then
  cat >> "$PUBSPEC" <<'YAML'

hooks:
  user_defines:
    sqlite3:
      source: system
      name: /usr/lib/libsqlite3.so.0
YAML
fi
# The in-app browser is not part of the TV app; leave its files out.
sed -i.bak -e '/- assets\/browser\//d' -e '/- assets\/licenses\/DarkReader\.txt/d' "$PUBSPEC"
rm -f "$PUBSPEC.bak"

sed -i.bak -E \
  -e "s/api-version=\"[0-9.]+\"/api-version=\"$API_VERSION\"/" \
  -e "s/(<manifest [^>]*) version=\"[0-9.]+\"/\1 version=\"$TIZEN_VERSION\"/" \
  "$MANIFEST"
rm -f "$MANIFEST.bak"

ARGS=(build tpk --release --device-profile tv --target-arch arm --dart-define=TIZEN_BUILD=true)
# Development: forward app logs to a LAN host (see lib/utils/remote_log_sink.dart).
if [[ -n "${REMOTE_LOG_URL:-}" ]]; then
  ARGS+=(--dart-define="REMOTE_LOG_URL=$REMOTE_LOG_URL")
fi
if [[ -n "$SECURITY_PROFILE" ]]; then
  ARGS+=(--security-profile "$SECURITY_PROFILE")
fi

cd "$ROOT"
flutter-tizen "${ARGS[@]}"

OUT_DIR="$ROOT/build/tizen/tpk"
TPK="$(ls -t "$OUT_DIR"/*.tpk | head -n1)"
DEST="$ROOT/build/tizen/plezy-retrowave-${APP_VERSION}-api${API_VERSION}.tpk"
cp "$TPK" "$DEST"
echo "Built $DEST"
