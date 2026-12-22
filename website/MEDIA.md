# Website media

From the repo root on a [configured Mac](../README.md#run-locally) with FFmpeg, libwebp and libx264, run the viewer test first. Stop if CGL skips it or the script may reuse stale captures in `zig-out/viewer/`.

```sh
zig build viewer-test -Doptimize=fast --summary all
sh website/media.sh
```

The script encodes the ten right-docked Metro views at 1050 × 730, using the visible RGB channels from the viewer. London uses `metro-live-right.png`. It also converts [the Thames recording](../docs/thames.gif) to a silent 15 fps H.264 clip and a matching first-frame poster. Both have a single extra row for 4:2:0 playback. The 1100 × 585 JPEG used by social previews keeps the original first frame without padding. The checked-in files were encoded with FFmpeg 7.1. Encoder versions can affect file hashes.

Map data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright). Keep this credit visible alongside the media. The SVG mark reproduces the header drawn in [the viewer](../src/main.zig).

## Fonts

The site serves unmodified Latin WOFF2 files from Google Fonts. Keep each font and its SIL Open Font License together in `public/assets/`.

| Font | Original file | License |
| --- | --- | --- |
| Space Grotesk variable, 300 to 700 | [v22](https://fonts.gstatic.com/s/spacegrotesk/v22/V8mDoQDjQSkFtoMM3T6r8E7mPbF4C_k3HqU.woff2) | [Space Grotesk OFL](https://github.com/google/fonts/blob/main/ofl/spacegrotesk/OFL.txt) |
| IBM Plex Mono Medium, 500 | [v23](https://fonts.gstatic.com/s/ibmplexmono/v23/-F6qfjptAgt5VM-kVkqdyU8n3twJwlBFgsAXHNk.woff2) | [IBM Plex Mono OFL](https://github.com/google/fonts/blob/main/ofl/ibmplexmono/OFL.txt) |
