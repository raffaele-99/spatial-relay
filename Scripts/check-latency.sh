#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/SpatialRelay/Audio"
tool="$root/Tools/LatencyProbe"
dir="$root/build/LatencyProbe"
app="$dir/Spatial Timing.app"
case "${1-}" in
    blackhole|airpods)
        if [[ $# == 2 ]]; then set -- "$@" 0; fi
        if [[ $# != 3 ]]; then echo "Expected route, duration in seconds and optional stall in milliseconds." >&2; exit 2; fi ;;
    build) ;;
    *) echo "Usage: $0 blackhole|airpods seconds [stall_ms]  or  $0 build" >&2; exit 2 ;;
esac

# Reuse the same signed bundle across trials to avoid unnecessary changes to
# the app's capture permission identity. Never start a probe during a build.
inputs=("$0" "$tool"/* "$src"/{AudioCaptureBridge.h,AudioCaptureBridge.mm,CoreAudioSupport.swift,RelayError.swift,AudioHardwareClient.swift,LiveTimeline.swift,LiveAudioPlayer.swift} "$root/SpatialRelay/RelayConfiguration.swift")
rebuild=false
for input in "${inputs[@]}"; do
    if [[ "$input" -nt "$dir/compiled" ]]; then rebuild=true; break; fi
done
if [[ "$rebuild" == true || ! -x "$dir/signal" || ! -x "$app/Contents/MacOS/Timing" ]]; then
    mkdir -p "$app/Contents/MacOS"
    cp "$tool/Info.plist" "$app/Contents/Info.plist"

    xcrun clang++ -mmacosx-version-min=14.2 -O2 -std=c++20 -fobjc-arc "$tool/Signal.mm" \
        -framework CoreAudio -framework Foundation -o "$dir/signal"
    xcrun clang++ -mmacosx-version-min=14.2 -O2 -std=c++20 -fobjc-arc -c \
        "$src/AudioCaptureBridge.mm" -o "$dir/bridge.o"
    xcrun swiftc -target arm64-apple-macos14.2 -O -swift-version 5 \
        -import-objc-header "$src/AudioCaptureBridge.h" \
        "$src"/{CoreAudioSupport,RelayError,AudioHardwareClient,LiveTimeline,LiveAudioPlayer}.swift \
        "$root/SpatialRelay/RelayConfiguration.swift" "$tool"/{Continuity,main}.swift \
        "$dir/bridge.o" -lc++ -o "$app/Contents/MacOS/Timing"
    codesign --force -s - "$app"
    touch "$dir/compiled"
fi
codesign --verify --deep --strict "$app"

if [[ "${1-}" == "build" ]]; then exit 0; fi
log="$(mktemp "$dir/result.XXXXXXXX")"
open -n -W --stdout "$log" --stderr "$log.err" "$app" --args "$@"
cat "$log"
cat "$log.err" >&2
grep -qx PASS "$log"
