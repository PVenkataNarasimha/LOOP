#!/usr/bin/env bash
# Builds the plugin host for arm64 Android and copies it into the app.
set -euo pipefail
source /d/Projects/MUSIC/tools/env.sh
cd /d/Projects/MUSIC/app/native
NB=$(ls -d "$MUSIC_TOOLS"/android-sdk/ndk/*/toolchains/llvm/prebuilt/windows-x86_64/bin)
export CC_aarch64_linux_android="$NB/clang.exe" CFLAGS_aarch64_linux_android="--target=aarch64-linux-android24" AR_aarch64_linux_android="$NB/llvm-ar.exe"
cargo build --release --lib --target aarch64-linux-android
mkdir -p ../android/app/src/main/jniLibs/arm64-v8a
cp target/aarch64-linux-android/release/libloop_native.so ../android/app/src/main/jniLibs/arm64-v8a/
