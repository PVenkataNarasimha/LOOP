#!/usr/bin/env bash
# Called by build-apk.ps1, which guards disk space on C:.
source /d/Projects/MUSIC/tools/env.sh
cd /d/Projects/MUSIC/app || exit 1
flutter build apk --release --target-platform android-arm64 --dart-define=UPDATE_REPO=PVenkataNarasimha/LOOP > /d/Projects/MUSIC/tools/cache/apk.log 2>&1
rc=$?
echo "BUILD_RC=$rc" >> /d/Projects/MUSIC/tools/cache/apk.log
