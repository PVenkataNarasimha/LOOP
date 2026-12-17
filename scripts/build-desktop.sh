#!/usr/bin/env bash
# Builds LOOP for Windows into build/windows/LOOP.exe.
# Needs Visual Studio Build Tools (C++ and the Windows SDK): the Rust MSVC
# target is used because the GNU one lacks the assembler newer crates need.
APP="$(cd "$(dirname "$0")/.." && pwd)"
ENV="${LOOP_ENV:-$APP/../tools/env.sh}"
[ -f "$ENV" ] && source "$ENV"
rustup target add x86_64-pc-windows-msvc >/dev/null 2>&1
cd "$APP/desktop" || exit 1
cargo build --release || exit 1
mkdir -p "$APP/build/windows"
cp target/x86_64-pc-windows-msvc/release/loop-desktop.exe "$APP/build/windows/LOOP.exe"
ls -la "$APP/build/windows/LOOP.exe"
