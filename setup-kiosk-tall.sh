#!/usr/bin/env bash
# Tall 24/48-slot stations. See scripts/setup-kiosk-tall.sh.
exec bash "$(cd "$(dirname "$0")" && pwd)/scripts/setup-kiosk-tall.sh" "$@"
