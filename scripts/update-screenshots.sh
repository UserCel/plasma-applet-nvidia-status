#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLET_ID="org.kde.usercel.nvidiastatus"
MAIN_ONLY=0

if [[ "${1:-}" == "--main-only" ]]; then
    MAIN_ONLY=1
fi

for cmd in kpackagetool6 plasmawindowed spectacle glxgears; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: required command '$cmd' not found." >&2
        exit 1
    fi
done

GLX_PID=""
WIN_PID=""
cleanup() {
    [[ -n "$WIN_PID" ]] && kill "$WIN_PID" 2>/dev/null || true
    [[ -n "$GLX_PID" ]] && kill "$GLX_PID" 2>/dev/null || true
}
trap cleanup EXIT

echo "1. Updating local Plasma applet package..."
kpackagetool6 -t Plasma/Applet -u "$REPO_ROOT/package" >/dev/null 2>&1 \
    || kpackagetool6 -t Plasma/Applet -i "$REPO_ROOT/package"

echo "2. Launching glxgears on NVIDIA dGPU..."
__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia glxgears -geometry 200x200+0+0 >/dev/null 2>&1 &
GLX_PID=$!
sleep 2

echo "3. Opening standalone applet window (keep it focused)..."
plasmawindowed "$APPLET_ID" >/dev/null 2>&1 &
WIN_PID=$!

echo "   Waiting 4s for GPU wake and process telemetry..."
sleep 4

trim_padding() {
    local img="$1"
    if command -v magick >/dev/null 2>&1; then
        magick "$img" -bordercolor none -fuzz 15% -trim +repage -border 16 "$img"
    fi
}

echo "4. Capturing main applet screenshot -> screenshot.png"
spectacle -b -n -a -o "$REPO_ROOT/screenshot.png"
trim_padding "$REPO_ROOT/screenshot.png"

if [[ "$MAIN_ONLY" -eq 0 ]]; then
    echo "5. Click the Settings (gear) button in the applet window and leave it focused."
    echo "   Capturing screenshot2.png in 6 seconds..."
    sleep 6
    spectacle -b -n -a -o "$REPO_ROOT/screenshot2.png"
    trim_padding "$REPO_ROOT/screenshot2.png"
    echo "Saved screenshot2.png"
fi

echo "Done!"
