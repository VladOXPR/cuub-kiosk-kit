#!/usr/bin/env bash
# Set up a tall 24- or 48-slot station (CS-24 / CS-S48). Same steps as
# setup-kiosk.sh. The one difference: it installs the tall POS
# (portrait layout, version "1.0.4 tall pilot") instead of the short-cabinet APK.
#
#   ./scripts/setup-kiosk-tall.sh                       # the one tablet on USB
#   ./scripts/setup-kiosk-tall.sh f3b278e4782a54e       # adb serial, if several are plugged in
#   ./scripts/setup-kiosk-tall.sh --skip-cabinet-check  # install even if the cabinet is not on CUUB
#
# A kiosk kit with apk/cuub-station-tall.apk installs that file (version in
# apk/tall-version.txt). From this repo it builds POSapp/cuub-station-app.
# Cabinet broker settings still come from WriteMQTTSNTool_boxed_s08s24s48A06.exe.
set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n '2,12p' "$0"
  exit 0
fi

export TALL_KIOSK=1
exec bash "$(cd "$(dirname "$0")" && pwd)/setup-kiosk.sh" "$@"
