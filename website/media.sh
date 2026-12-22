#!/bin/sh
# Refresh the checked-in website captures after zig build viewer-test on macOS.
set -eu
cd "$(dirname "$0")/.."
out=website/public/assets
work=$(mktemp -d website/.media.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

still() {
    ffmpeg -v error -i "$1" -vf "$2" -frames:v 1 -pix_fmt yuv420p -c:v libwebp \
        -compression_level 6 -quality 86 "$work/$3.webp"
}

for city in london lisbon newyork singapore sydney capetown toronto buenosaires tokyo barcelona; do
    capture=$city
    if [ "$city" = london ]; then capture=metro; fi
    still "zig-out/viewer/$capture-live-right.png" null "$city"
done

# Keep the first frame as the reduced-motion poster. Pad one row for H.264.
pad='pad=iw:ceil(ih/2)*2:0:0:color=0x101020'
still docs/thames.gif "$pad" thames
ffmpeg -v error -i docs/thames.gif -frames:v 1 -pix_fmt yuvj444p -q:v 5 "$work/thames.jpg"
ffmpeg -v error -i docs/thames.gif -vf "fps=15,$pad,format=yuv420p" \
    -an -c:v libx264 -crf 25 -preset slow -movflags +faststart "$work/thames.mp4"
mv "$work"/* "$out"/
