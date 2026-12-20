#!/bin/zsh
# Restart the SplashUI menu-bar app and its managed engine, ending with the
# engine verified serving. The app launches the engine itself on startup when
# the port is not serving (else it adopts), so quitting the app and relaunching
# is a full engine+UI restart. Usage: ./restart_app.sh [timeout_secs]
set -eu
cd "$(dirname "$0")"
APP="$PWD/build/SplashUI.app"
PORT=8123
KEY=splash-standalone-1
TIMEOUT="${1:-240}"

# Quit the old UI; its managed engine child goes with it.
pkill -f "SplashUI.app/Contents/MacOS/splash-launcher" 2>/dev/null || true
# An orphaned/adopted engine on the port would make the fresh app adopt it.
pkill -f "server.server .*--port ${PORT}" 2>/dev/null || true
sleep 1

open "$APP"

end=$((SECONDS + TIMEOUT))
while (( SECONDS < end )); do
  if curl -sf "http://127.0.0.1:${PORT}/v1/models" -H "Authorization: Bearer ${KEY}" >/dev/null 2>&1; then
    echo "engine ready on :${PORT}"
    exit 0
  fi
  sleep 2
done
echo "engine not ready after ${TIMEOUT}s — app is running, check its error modal" >&2
exit 1