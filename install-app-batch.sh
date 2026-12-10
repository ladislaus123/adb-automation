#!/usr/bin/env bash
# =============================================================================
# install-app-batch.sh
# Builds the notification-listener-app APK and installs it onto the fixed set
# of devices below, all pointed at the backend. Everything is hardcoded — just
# run it:
#
#   ./install-app-batch.sh
#
# Each phone comes up already configured: server URL, API key, and a device
# label equal to its registered devices.name (the number). The only manual
# step left is granting notification access on the phone.
# =============================================================================

set -uo pipefail

# ----------------------------- HARDCODED CONFIG ------------------------------
BACKEND_URL="https://adbandroid.win"
API_KEY="12345678"
DEVICES=(57 55 54 49 50 47 46 45 44 43 42 38 33)
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$SCRIPT_DIR/notification-listener-app"
APK_PATH="$APP_DIR/app/build/outputs/apk/debug/app-debug.apk"

# ---------------------------------------------------------------------------
# 1. Build the APK with the backend URL and API key baked in. These are read
#    by build.gradle.kts from the environment (overriding .env for this build
#    only; the on-disk .env is left untouched) and compiled into BuildConfig.
# ---------------------------------------------------------------------------
echo "[*] Building notification-listener-app APK..."
echo "    BACKEND_URL=$BACKEND_URL"
echo "    ADB_AUTOMATION_API_KEY=$API_KEY"
chmod +x "$APP_DIR/gradlew" 2>/dev/null || true
if ! ( cd "$APP_DIR" && BACKEND_URL="$BACKEND_URL" ADB_AUTOMATION_API_KEY="$API_KEY" ./gradlew assembleDebug ); then
  echo "[-] Gradle build failed." >&2
  exit 1
fi
if [ ! -f "$APK_PATH" ]; then
  echo "[-] Build finished but APK not found at: $APK_PATH" >&2
  exit 1
fi
echo "[*] APK: $APK_PATH"
echo "[*] Devices: ${DEVICES[*]}"
echo

# ---------------------------------------------------------------------------
# 2. Resolve a device name/id to its ADB serial + registered name via the DB.
#    Prints "serial<TAB>name".
# ---------------------------------------------------------------------------
resolve_serial() {
  (cd "$SCRIPT_DIR" && python - "$1" <<'PY'
import sys

from adb_automation.db import init_database, open_database
from adb_automation.devices import device_serial, find_device

conn = open_database()
try:
    init_database(conn)
    device = find_device(conn, sys.argv[1])
    if not device:
        sys.exit(1)
    sys.stdout.write(device_serial(device) + "\t" + str(device["name"]))
finally:
    conn.close()
PY
  )
}

# ---------------------------------------------------------------------------
# 3. Install onto every device, collecting results for a final summary.
# ---------------------------------------------------------------------------
INSTALLED=()
FAILED=()

for DEVICE in "${DEVICES[@]}"; do
  echo "============================================================"
  echo "[*] Device '$DEVICE': resolving ADB serial..."
  RESOLVED="$(resolve_serial "$DEVICE")"
  if [ $? -ne 0 ] || [ -z "$RESOLVED" ]; then
    echo "[-] No registered device matches '$DEVICE'. Skipping." >&2
    FAILED+=("$DEVICE (not registered)")
    continue
  fi
  SERIAL="${RESOLVED%%$'\t'*}"   # before the tab
  NAME="${RESOLVED#*$'\t'}"      # after the tab: devices.name
  echo "[*] Resolved '$DEVICE' -> $SERIAL (name: $NAME)"

  if [[ "$SERIAL" == *:* ]]; then
    echo "[*] Wi-Fi device — connecting..."
    adb connect "$SERIAL" >/dev/null 2>&1 || true
  fi

  # Set the on-device name to the registered devices.name BEFORE install, so
  # the app seeds its device label from Settings.Global.DEVICE_NAME on first
  # run (see Prefs.ensureDefaults / defaultDeviceName). adb runs as the shell
  # uid, which can write global settings; no root required.
  echo "[*] Setting device label to '$NAME'..."
  adb -s "$SERIAL" shell settings put global device_name "$NAME" >/dev/null 2>&1 \
    || echo "[WARN] Could not set device_name on $SERIAL (label may fall back to Build.MODEL)." >&2

  echo "[*] Installing $(basename "$APK_PATH") onto $SERIAL..."
  if adb -s "$SERIAL" install -r "$APK_PATH"; then
    echo "[+] '$DEVICE' ($SERIAL): installed, label '$NAME'."
    INSTALLED+=("$DEVICE")
  else
    echo "[-] '$DEVICE' ($SERIAL): adb install failed." >&2
    FAILED+=("$DEVICE ($SERIAL)")
  fi
  echo
done

# ---------------------------------------------------------------------------
# 4. Summary.
# ---------------------------------------------------------------------------
echo "============================================================"
echo "[=] Done. ${#INSTALLED[@]} installed, ${#FAILED[@]} failed."
if [ "${#INSTALLED[@]}" -gt 0 ]; then
  echo "    Installed: ${INSTALLED[*]}"
fi
if [ "${#FAILED[@]}" -gt 0 ]; then
  echo "    Failed:    ${FAILED[*]}"
fi
echo
echo "    On each phone, open 'Notif Listener' and tap 'Grant notification"
echo "    access', then enable it for this app in system settings."
echo "    Server URL ($BACKEND_URL), API key ($API_KEY) and device label"
echo "    are prefilled."

[ "${#FAILED[@]}" -eq 0 ]
