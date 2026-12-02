#!/usr/bin/env bash
# Called by build-apk.ps1, which guards disk space on C:.
# LOOP_ENV points at a script that puts Flutter, the JDK and the Android SDK on PATH.
APP="$(cd "$(dirname "$0")/.." && pwd)"
ENV="${LOOP_ENV:-$APP/../tools/env.sh}"
[ -f "$ENV" ] && source "$ENV"
LOG="${LOOP_BUILD_LOG:-${MUSIC_TOOLS:-$APP/build}/cache/apk.log}"
mkdir -p "$(dirname "$LOG")"
cd "$APP" || exit 1
flutter build apk --release --target-platform android-arm64 --dart-define=UPDATE_REPO=PVenkataNarasimha/LOOP > "$LOG" 2>&1
rc=$?
echo "BUILD_RC=$rc" >> "$LOG"
