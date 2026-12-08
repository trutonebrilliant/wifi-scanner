#!/bin/bash
# Runs WiFiScanner in terminal mode.
#
# macOS treats a program started from Terminal as Terminal itself for privacy
# permissions, and Terminal cannot get Location Services, so network names and
# BSSIDs stay hidden. Launching through `open` makes WiFiScanner.app the
# responsible app, so the permission you gave the app applies here too.
# Set WIFISCAN_DIRECT=1 to skip that and run the binary directly.

SELF="$(realpath "$0" 2>/dev/null || echo "$0")"
APP="$(cd "$(dirname "$SELF")" && pwd)/WiFiScanner.app"
BIN="$APP/Contents/MacOS/WiFiScanner"

if [ "${WIFISCAN_DIRECT:-0}" = 1 ] || ! open --help 2>&1 | grep -q -- '--stdout'; then
  exec "$BIN" --cli "$@"
fi

TMP="$(mktemp -d)"
mkfifo "$TMP/out" "$TMP/err"
stop_app() { pkill -f "$BIN --cli" 2>/dev/null; }
trap 'stop_app; rm -rf "$TMP"; exit 130' INT TERM
trap 'rm -rf "$TMP"' EXIT

cat "$TMP/out" & OUT=$!
cat "$TMP/err" >&2 & ERR=$!

if ! open -n -g -W --stdout "$TMP/out" --stderr "$TMP/err" -a "$APP" --args --cli "$@"; then
  kill "$OUT" "$ERR" 2>/dev/null
  exec "$BIN" --cli "$@"
fi
wait "$OUT" "$ERR"
