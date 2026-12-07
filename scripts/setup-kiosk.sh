#!/usr/bin/env bash
# Set up one kiosk tablet for CUUB, start to finish. Plug in the tablet and run:
#
#   ./scripts/setup-kiosk.sh                       # the one tablet on USB
#   ./scripts/setup-kiosk.sh 88b9226               # adb serial, if several are plugged in
#   ./scripts/setup-kiosk.sh --skip-cabinet-check  # install even if the cabinet is not on CUUB
#   Tall 24/48-slot stations: ./scripts/setup-kiosk-tall.sh
#
#   1. Checks the laptop (adb, gcloud login) and reads the station ID from the tablet.
#   2. Sets the T-Mobile IoT APN so the tablet (and through it the cabinet) has mobile data,
#      enrolls a new station on the broker VM (MQTT password, gateway allowlist), then waits
#      until the cabinet is on the CUUB broker; the pilot app cannot rent otherwise.
#   3. Installs the CUUB pilot app (1.0.2-pilot, updates from the prod manifest) and configures
#      Android: permissions, Home, no lock screen, T-Mobile IoT data. In a kiosk kit
#      (scripts/build-kiosk-kit.sh) it installs the kit's APK instead of building one.
#   4. Backs up the Relink app (kit: relink-backup/<station>/, repo: .seed-cache/relink-backup/)
#      and uninstalls it.
#   5. Waits for the kiosk's first heartbeat in cuub-api.
#   6. Asks you to swap the laptop for the M2 reader and power-cycle the station, then
#      waits until the cabinet answers cuub-api again and the reader connects.
#
# Safe to run again on the same tablet. Undo: ./scripts/reset-to-relink.sh
# Needs gcloud (gcloud auth login) and curl. Outside a kit also adb and Android Studio (JDK).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib/provision-common.sh
source "$ROOT/scripts/lib/provision-common.sh"

PROJECT="${GCP_PROJECT:-keyextract-482721}"
API_URL="${CUUB_API_URL:-https://platform.cuub.tech}"
BROKER_VM=mqtt
BROKER_ZONE=us-central1-a

CHECK_CABINET=1
DEVICE_ARG=""
for arg in "$@"; do
  case "$arg" in
    --skip-cabinet-check) CHECK_CABINET=0 ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $arg" >&2; exit 1 ;;
    *) DEVICE_ARG="$arg" ;;
  esac
done

step() { echo; echo "=== $* ==="; }
die() { echo; echo "STOP: $*" >&2; exit 1; }

# Tall cabinets use the portrait POS. A kit ships apk/cuub-station-tall.apk;
# this repo builds POSapp/cuub-station-app. Sets OTA_VERSION_NAME for the heartbeat check.
install_tall_pos() {
  local device="$1"
  local tall_apk="$ROOT/apk/cuub-station-tall.apk"
  local app_dir="$ROOT/POSapp/cuub-station-app"
  local built="$app_dir/app/build/outputs/apk/release/app-release.apk"

  if [[ -f "$tall_apk" ]]; then
    [[ -f "$ROOT/apk/tall-version.txt" ]] \
      || die "apk/cuub-station-tall.apk is present but apk/tall-version.txt is missing"
    OTA_VERSION_NAME="$(head -1 "$ROOT/apk/tall-version.txt" | tr -d '\r')"
    echo "  installing tall POS $OTA_VERSION_NAME from this kit"
    SETUP_KIOSK=1 bash "$ROOT/scripts/provision-station.sh" --apk "$tall_apk" "$device" || return 1
    return 0
  fi

  [[ -x "$app_dir/gradlew" ]] || die "tall POS project not found at POSapp/cuub-station-app (and no apk/cuub-station-tall.apk)"
  export OTA_VERSION_NAME="${OTA_VERSION_NAME:-1.0.4 tall pilot}"
  export_pilot_build_env "$PROJECT"
  ensure_java_home
  if [[ -z "${JAVA_HOME:-}" && -d "$HOME/.local/jdk-17.0.21+9/Contents/Home" ]]; then
    export JAVA_HOME="$HOME/.local/jdk-17.0.21+9/Contents/Home"
  fi
  if [[ -z "${ANDROID_HOME:-}" && -d "$HOME/Library/Android/sdk" ]]; then
    export ANDROID_HOME="$HOME/Library/Android/sdk"
  fi
  [[ -n "${JAVA_HOME:-}" ]] || die "no JDK. Install Android Studio, or set JAVA_HOME."
  [[ -n "${ANDROID_HOME:-}" ]] || die "Android SDK not found. Set ANDROID_HOME."
  echo "  building tall POS $OTA_VERSION_NAME, updates from $OTA_MANIFEST_URL"
  (
    cd "$app_dir"
    ./gradlew --quiet :app:assembleRelease \
      -POTA_MANIFEST_URL="$OTA_MANIFEST_URL" \
      -PKEEP_CUUB_HOME=true \
      -PCUUB_GATEWAY_MODE=true \
      -PKIOSK_API_TOKEN="$KIOSK_API_TOKEN" \
      -POTA_VERSION_NAME="$OTA_VERSION_NAME" \
      -POTA_VERSION_CODE="$OTA_VERSION_CODE"
  ) || return 1
  [[ -f "$built" ]] || die "tall POS build failed — no APK at $built"
  SETUP_KIOSK=1 bash "$ROOT/scripts/provision-station.sh" --apk "$built" "$device" || return 1
}

MACHINE_TOKEN=""
STATION=""
PYTHON=""

station_json() {
  curl -fsS "$API_URL/stations/by-manufacture/$STATION" \
    --config <(printf 'header = "Authorization: Bearer %s"\n' "$MACHINE_TOKEN")
}

# json_field '<station json>' cabinet.seenAt → value, or empty when missing.
json_field() {
  "$PYTHON" - "$1" "$2" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except ValueError:
    sys.exit(0)
d = d.get("data", d)
for key in sys.argv[2].split("."):
    d = d.get(key) if isinstance(d, dict) else None
if d is not None:
    print(str(d).lower() if isinstance(d, bool) else d)
PY
}

cabinet_seen() {
  [[ -n "$(json_field "$(station_json 2>/dev/null || true)" cabinet.seenAt)" ]] && return 0
  gcloud compute ssh "$BROKER_VM" --zone "$BROKER_ZONE" --project "$PROJECT" --quiet \
    --command "sudo docker logs --since 24h deploy-mosquitto-1 2>&1 | grep -c \"u.$STATION.)\"" 2>/dev/null \
    | tail -1 | grep -qv '^0$'
}

# Runs a script on the broker VM as root. The station ID is checked against
# a strict pattern in step 1 before anything reaches here.
on_broker_vm() {
  gcloud compute ssh "$BROKER_VM" --zone "$BROKER_ZONE" --project "$PROJECT" --quiet \
    --command "sudo bash -s" 2>/dev/null
}

# A cabinet works only once the broker VM knows it twice over:
#   - its MQTT password (else mosquitto says "not authorised" and step 2 hangs);
#   - the gateway's STATION_ALLOWLIST (else the gateway drops its reports and
#     cuub-api never sees the cabinet, so step 6 hangs).
# Both are added here when missing. Already-enrolled stations change nothing.
# Adding to the allowlist restarts the gateway, so it then adds every station
# registered in cuub-api at once: the next new stations skip the restart.
enroll_script() {
  cat <<REMOTE
set -euo pipefail
cd /opt/cuub-mqtt/deploy
if grep -q '^$STATION:' secrets/passwords; then
  echo "password=present"
else
  bash scripts/sync-station-passwords.sh >&2
  grep -q '^$STATION:' secrets/passwords && echo "password=added" || echo "password=missing"
fi
if grep '^STATION_ALLOWLIST=' .env | tr -d '"' | cut -d= -f2- | tr ',' '\n' | grep -qx '$STATION'; then
  echo "allowlist=present"
else
  bash scripts/sync-station-passwords.sh >&2
  missing="\$(comm -23 \
    <(cut -d: -f1 secrets/passwords | grep -vx cuub-gateway | sort -u) \
    <(grep '^STATION_ALLOWLIST=' .env | tr -d '"' | cut -d= -f2- | tr ',' '\n' | sort -u) \
    | grep -E '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}\$' | paste -sd, -)"
  [[ ",\$missing," == *",$STATION,"* ]] || missing="\${missing:+\$missing,}$STATION"
  cp -p .env ".env.\$(date -u +%Y%m%dT%H%M%SZ).bak"
  sed -i -E "s/^(STATION_ALLOWLIST=\"?)([^\"]*)(\"?)\\\$/\1\2,\$missing\3/" .env
  echo "allowlist_added=\$(tr ',' '\n' <<<"\$missing" | wc -l)"
  docker compose --env-file .env -f docker-compose.yml up -d --no-deps gateway >&2
  for _ in \$(seq 1 24); do
    [[ "\$(docker inspect -f '{{.State.Health.Status}}' deploy-gateway-1)" == healthy ]] && break
    sleep 5
  done
  echo "allowlist=added gateway=\$(docker inspect -f '{{.State.Health.Status}}' deploy-gateway-1)"
fi
REMOTE
}

enroll_station() {
  local out
  out="$(enroll_script | on_broker_vm)" || true
  case "$out" in
    *password=present*) ;;
    *password=added*) echo "  added $STATION's broker password (from cuub-api)" ;;
    *password=missing*) die "cuub-api has no MQTT password for $STATION, so the broker cannot accept it.
  Check the station in the dashboard, then run this again." ;;
    *) die "could not reach the broker VM to enroll $STATION. Your Google account needs SSH and
  sudo on VM '$BROKER_VM' in $PROJECT. Ask an admin, or run this again with --skip-cabinet-check
  after an admin has run sync-station-passwords.sh and added $STATION to STATION_ALLOWLIST." ;;
  esac
  case "$out" in
    *allowlist=present*) ;;
    *"allowlist=added gateway=healthy"*)
      echo "  added $STATION and $(( $(sed -n 's/.*allowlist_added=\([0-9]*\).*/\1/p' <<<"$out") - 1 )) other registered stations to the gateway allowlist"
      echo "  (the gateway restarted; rents paused ~30 s)" ;;
    *allowlist=added*) die "added $STATION to the gateway allowlist, but the gateway did not come back
  healthy. On the VM: cd /opt/cuub-mqtt && bash deploy/scripts/vm-setup.sh" ;;
    *) die "could not check the gateway allowlist for $STATION on the broker VM." ;;
  esac
}

step "1/6 Laptop and tablet"
command -v gcloud >/dev/null || die "the Google Cloud CLI (gcloud) is not installed: https://cloud.google.com/sdk/docs/install"
for cmd in adb curl; do
  command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
MACHINE_TOKEN="$(gcloud secrets versions access latest --secret machine-api-token --project "$PROJECT" 2>/dev/null)" \
  || die "gcloud could not read the API token. Run: gcloud auth login
  (with a Google account that has access to project $PROJECT)"
PYTHON="$(kit_python)"
[[ -n "$PYTHON" ]] || die "no Python found; gcloud normally brings its own. Reinstall the Google Cloud CLI."
DEVICE="$(pick_device "$DEVICE_ARG")"
ADB=(adb -s "$DEVICE")
"${ADB[@]}" get-state >/dev/null
STATION="$("${ADB[@]}" shell cat /sdcard/Download/station.txt 2>/dev/null | tr -d '\r' | head -1 || true)"
[[ "$STATION" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] \
  || die "the tablet has no station ID in /sdcard/Download/station.txt"
json="$(station_json)" || die "could not find $STATION in cuub-api (missing station, or no internet on the laptop)"
echo "  tablet $DEVICE is station $STATION"
echo "  venue: $(json_field "$json" currentLocation.title), plan: $(json_field "$json" pricePlan.name)"
echo "  kiosk app now: $(json_field "$json" appVersion)"
if [[ "$("${ADB[@]}" shell getprop ro.build.type | tr -d '\r')" != "userdebug" ]]; then
  echo "  WARN: not a userdebug build; the APN step and a downgrade from OTA 0.9.x can fail" >&2
fi

step "2/6 Cabinet on the CUUB broker"
# The cabinet reaches the broker over the tablet's mobile data, so a SIM
# without the T-Mobile IoT APN keeps the cabinet offline. Set it up first.
tablet_online() {
  "${ADB[@]}" shell ping -c 1 -W 3 8.8.8.8 2>/dev/null | grep -q ' 0% packet loss'
}
if [[ "$CHECK_CABINET" -eq 1 ]]; then
  provision_tmobile_iot_apn
  echo "  SIM $("${ADB[@]}" shell getprop gsm.sim.operator.numeric | tr -d '\r') ($("${ADB[@]}" shell getprop gsm.sim.operator.alpha | tr -d '\r')), state $("${ADB[@]}" shell getprop gsm.sim.state | tr -d '\r')"
  online=0
  for _ in $(seq 1 12); do
    if tablet_online; then online=1; break; fi
    sleep 5
  done
  [[ "$online" -eq 1 ]] || die "the tablet has no mobile internet, so the cabinet cannot reach the broker.
  Check the SIM is seated and active (T-Mobile IoT codes 310260/311882 get the APN set here),
  then run this again. Data state: $("${ADB[@]}" shell dumpsys telephony.registry 2>/dev/null | tr -d '\r' | grep -m1 -o 'mDataConnectionState=[-0-9]*')"
  echo "  tablet has mobile internet"
fi
if [[ "$CHECK_CABINET" -eq 0 ]]; then
  echo "  skipped (--skip-cabinet-check)"
elif enroll_station && cabinet_seen; then
  echo "  cabinet has logged in to mqtt.cuub.tech"
else
  echo "  Not on the CUUB broker yet. Power-cycle the station; waiting up to 5 min …"
  seen=0
  for _ in $(seq 1 20); do
    sleep 15
    if cabinet_seen; then seen=1; break; fi
  done
  [[ "$seen" -eq 1 ]] || die "the cabinet never logged in to mqtt.cuub.tech. Read back WriteAddress
  (mqtt.cuub.tech / 8883) and WriteSecurity, power-cycle, and run this again. Only the tablet's
  mobile data settings changed."
  echo "  cabinet has logged in to mqtt.cuub.tech"
fi

step "3/6 CUUB pilot app"
if [[ -n "${TALL_KIOSK:-}" ]]; then
  install_tall_pos "$DEVICE" \
    || die "install or verify failed (see the FAIL lines above). Relink was disabled but not uninstalled; fix and run again."
elif [[ -f "$KIT_APK" ]]; then
  OTA_VERSION_NAME="$(tr -d '[:space:]' < "$ROOT/apk/version.txt")"
  echo "  installing $OTA_VERSION_NAME from this kit"
  SETUP_KIOSK=1 bash "$ROOT/scripts/provision-station.sh" --apk "$KIT_APK" "$DEVICE" \
    || die "install or verify failed (see the FAIL lines above). Relink was disabled but not uninstalled; fix and run again."
else
  export_pilot_build_env "$PROJECT"
  echo "  building $OTA_VERSION_NAME, updates from $OTA_MANIFEST_URL"
  SETUP_KIOSK=1 bash "$ROOT/scripts/provision-station.sh" --source local "$DEVICE" \
    || die "install or verify failed (see the FAIL lines above). Relink was disabled but not uninstalled; fix and run again."
fi

step "4/6 Remove Relink"
wait_for_usb "$DEVICE"
read -r relink_path relink_user <<< "$(relink_on_disk "$DEVICE")"
if [[ -z "$relink_path" ]]; then
  echo "  Relink is not on the tablet"
else
  backup="$RELINK_BACKUP_DIR/$STATION"
  backed_up=0
  if ls "$backup"/*.apk >/dev/null 2>&1; then
    backed_up=1
  else
    mkdir -p "$backup"
    relink_apks="$("${ADB[@]}" shell "ls '$relink_path'/*.apk" 2>/dev/null | tr -d '\r' || true)"
    backed_up=1
    [[ -n "$relink_apks" ]] || backed_up=0
    while IFS= read -r apk; do
      [[ -n "$apk" ]] || continue
      if ! pulled="$("${ADB[@]}" pull "$apk" "$backup/" 2>&1)"; then
        echo "$pulled" >&2
        backed_up=0
      fi
    done <<< "$relink_apks"
    "${ADB[@]}" shell dumpsys package "$RELINK_PKG" | tr -d '\r' \
      | awk '/versionCode=|versionName=/ && n < 2 {print; n++}' > "$backup/version.txt" || true
  fi
  if [[ "$backed_up" -eq 0 ]]; then
    echo "  WARN: could not back up Relink from $relink_path, so it stays installed (disabled and hidden, it cannot start)" >&2
  else
    echo "  Relink backed up in ${backup#"$KIT_ROOT/"}"
    if [[ "$relink_user" == "installed=false" ]]; then
      echo "  Relink already uninstalled"
    elif "${ADB[@]}" shell pm uninstall -k --user 0 "$RELINK_PKG" | tr -d '\r' | grep -q Success; then
      echo "  uninstalled $RELINK_PKG"
    else
      echo "  WARN: Android refused the uninstall; Relink stays disabled and hidden, so it still cannot start" >&2
    fi
  fi
fi
home="$(home_package "$DEVICE")"
[[ "$home" == "$CUUB_PKG" ]] || die "Home is ${home:-none}, not CUUB"
echo "  Home is CUUB"
if [[ "$(device_owner_pkg "$DEVICE")" == *"$CUUB_PKG"* ]]; then
  ota_status="yes"
else
  ota_status="NO: CUUB is not device owner, so an OTA update would wait for a tap on the screen"
fi

step "5/6 First heartbeat in cuub-api"
beat=0
for _ in $(seq 1 24); do
  json="$(station_json 2>/dev/null || true)"
  if [[ "$(json_field "$json" appVersion)" == "$OTA_VERSION_NAME" && "$(json_field "$json" online)" == "true" ]]; then
    beat=1
    break
  fi
  sleep 5
done
[[ "$beat" -eq 1 ]] || die "no heartbeat from $OTA_VERSION_NAME after 2 min. Check the tablet's internet:
  adb -s $DEVICE shell 'cmd phone data disable; cmd phone data enable'"
echo "  kiosk online on $OTA_VERSION_NAME"

step "6/6 Power-cycle, card reader"
# The cabinet's broker session runs through com.yszc.serialports on the tablet,
# and the cabinet only logs in at power-up. Removing Relink drops that session.
echo "  1. Unplug the laptop from the tablet and plug the M2 card reader into the tablet's USB."
echo "  2. Power-cycle the station (off 10 s, then on). The cabinet has to log in again"
echo "     now that Relink is gone; until then it cannot rent."
since="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
echo "  Waiting up to 10 min for the cabinet and the reader (Ctrl-C is safe; the kiosk is set up) …"
cabinet="" reader="" nudged=0
for i in $(seq 1 120); do
  json="$(station_json 2>/dev/null || true)"
  seen="$(json_field "$json" cabinet.seenAt)"
  if [[ -n "$seen" ]] && (( ${seen//[^0-9]/} >= ${since//[^0-9]/} )); then
    status=answering
  else
    status="silent since ${seen:-never}"
  fi
  [[ "$status" != "$cabinet" ]] && echo "  cabinet: $status"
  cabinet="$status"
  status="$(json_field "$json" readerStatus)"
  [[ "$status" != "$reader" ]] && echo "  reader: ${status:-unknown}"
  reader="$status"
  [[ "$cabinet" == answering && "$reader" == connected ]] && break
  if [[ "$cabinet" != answering && "$i" -eq 48 && "$nudged" -eq 0 ]]; then
    echo "  Cabinet still silent after 4 min: power-cycle the station once more."
    nudged=1
  fi
  sleep 5
done

json="$(station_json 2>/dev/null || true)"
echo
echo "=== $STATION done ==="
echo "  kiosk    $(json_field "$json" appVersion), online=$(json_field "$json" online)"
echo "  ota      $ota_status"
echo "  reader   $(json_field "$json" readerStatus)"
echo "  cabinet  online=$(json_field "$json" cabinet.online), slots=$(json_field "$json" cabinet.slots), banks=$(json_field "$json" cabinet.occupied)"
[[ "$reader" == "connected" ]] || echo "  The reader is not ready: check the M2 is on the tablet's USB and charged."
[[ "$cabinet" == answering ]] || die "the cabinet has not answered since the power-cycle, so the station cannot rent.
  Power-cycle it again and watch the dashboard. If it stays offline, check the serial cable
  between the tablet and the cabinet board, and that com.yszc.serialports is installed."
echo "  Last step: one test rent and return."
