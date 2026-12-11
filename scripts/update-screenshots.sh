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
TARGET_DIR="$HOME/.local/share/plasma/plasmoids/$APPLET_ID"
if [[ -d "$TARGET_DIR" ]]; then
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --delete "$REPO_ROOT/package/" "$TARGET_DIR/"
    else
        cp -a "$REPO_ROOT/package/." "$TARGET_DIR/"
    fi
else
    kpackagetool6 -t Plasma/Applet -i "$REPO_ROOT/package"
fi

echo "2. Launching glxgears on NVIDIA dGPU..."
__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia glxgears -geometry 200x200+0+0 >/dev/null 2>&1 &
GLX_PID=$!
sleep 2

echo "3. Opening standalone applet window (keep it focused)..."
plasmawindowed "$APPLET_ID" >/dev/null 2>&1 &
WIN_PID=$!

echo "   Waiting 4s for GPU wake and process telemetry..."
sleep 4

append_taskbar_icon() {
    local img="$1"
    if ! command -v magick >/dev/null 2>&1; then
        return
    fi
    local bg img_w img_h btn_s gap strip_h tmp_padded tmp_mask tmp_icon tmp_btn tmp_strip
    tmp_padded=$(mktemp --suffix=.png)
    tmp_mask=$(mktemp --suffix=.png)
    tmp_icon=$(mktemp --suffix=.png)
    tmp_btn=$(mktemp --suffix=.png)
    tmp_strip=$(mktemp --suffix=.png)

    # Sample client background color, add breathing room, and round corners like a Plasma popup
    bg=$(magick "$img" -depth 8 -format "#%[hex:u.p{4,4}]" info: | cut -c1-7)
    magick "$img" -bordercolor "$bg" -border 10 "$tmp_padded"
    img_w=$(magick identify -format "%w" "$tmp_padded")
    img_h=$(magick identify -format "%h" "$tmp_padded")

    magick -size "${img_w}x${img_h}" xc:none -fill white \
        -draw "roundrectangle 0,0 $((img_w-1)),$((img_h-1)) 12,12" "$tmp_mask"
    magick "$tmp_padded" "$tmp_mask" -alpha Set -compose DstIn -composite \
        -compose Over -fill none -stroke '#3f444a' -strokewidth 1 \
        -draw "roundrectangle 1,1 $((img_w-2)),$((img_h-2)) 12,12" \
        "$tmp_padded"

    btn_s=72
    gap=8
    strip_h=$((btn_s + gap + 4))

    # Render green NVIDIA icon
    magick -background none "$REPO_ROOT/package/contents/assets/nvidia-active.svg" \
        -resize 40x40 -fill '#76b900' -colorize 100 "$tmp_icon"

    # Build rounded dark Plasma dock/panel icon button with top active indicator
    magick -size "${btn_s}x${btn_s}" xc:none \
        -fill "$bg" -stroke '#3f444a' -strokewidth 1 \
        -draw "roundrectangle 1,1 $((btn_s-2)),$((btn_s-2)) 10,10" \
        -stroke none -fill '#3daee9' \
        -draw "roundrectangle $((btn_s/2 - 14)),2 $((btn_s/2 + 14)),6 2,2" \
        "$tmp_icon" -gravity center -composite \
        "$tmp_btn"

    # Place button centered directly below the rounded applet popup
    magick -size "${img_w}x${strip_h}" xc:none \
        "$tmp_btn" -gravity north -geometry "+0+${gap}" -composite \
        "$tmp_strip"

    magick "$tmp_padded" "$tmp_strip" -background none -append "$img"
    rm -f "$tmp_padded" "$tmp_mask" "$tmp_icon" "$tmp_btn" "$tmp_strip"
}

round_window_corners() {
    local img="$1"
    if ! command -v magick >/dev/null 2>&1; then
        return
    fi
    local img_w img_h tmp_mask
    tmp_mask=$(mktemp --suffix=.png)
    img_w=$(magick identify -format "%w" "$img")
    img_h=$(magick identify -format "%h" "$img")

    magick -size "${img_w}x${img_h}" xc:none -fill white \
        -draw "roundrectangle 0,0 $((img_w-1)),$((img_h-1)) 12,12" "$tmp_mask"
    magick "$img" "$tmp_mask" -alpha Set -compose DstIn -composite \
        -compose Over -fill none -stroke '#3f444a' -strokewidth 1 \
        -draw "roundrectangle 1,1 $((img_w-2)),$((img_h-2)) 12,12" \
        "$img"
    rm -f "$tmp_mask"
}

echo "4. Capturing main applet screenshot -> screenshot2.png"
spectacle -b -n -a -e -S -o "$REPO_ROOT/screenshot2.png"
append_taskbar_icon "$REPO_ROOT/screenshot2.png"
echo "Saved screenshot2.png"

if [[ "$MAIN_ONLY" -eq 0 ]]; then
    echo "5. Click the Settings (gear) button in the applet window and leave it focused."
    echo "   Capturing screenshot.png in 6 seconds..."
    sleep 6
    spectacle -b -n -a -e -S -o "$REPO_ROOT/screenshot.png"
    round_window_corners "$REPO_ROOT/screenshot.png"
    echo "Saved screenshot.png"
fi

echo "Done!"
