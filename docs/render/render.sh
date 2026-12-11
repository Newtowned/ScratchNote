#!/bin/bash
# Regenerates docs/media: frames are drawn offscreen by the app's own VimEngine, VimTextView and MarkdownStyler.
# Needs ffmpeg and ImageMagick (brew install ffmpeg imagemagick).
set -euo pipefail
cd "$(dirname "$0")/../.."
TMP="$(mktemp -d)"
swiftc -swift-version 5 -suppress-warnings \
  Sources/VimEngine.swift Sources/VimTextView.swift Sources/MarkdownStyler.swift Sources/MarkdownParser.swift \
  docs/render/main.swift -o "$TMP/render"
"$TMP/render" "$TMP/stills" stills
"$TMP/render" "$TMP/frames" video
for f in insert normal visual rendered; do cp "$TMP/stills/still-$f.png" docs/media/; done
ffmpeg -y -loglevel error -framerate 30 -i "$TMP/frames/f%05d.png" -c:v libx264 -pix_fmt yuv420p -crf 21 -preset slow -movflags +faststart docs/media/demo.mp4
ffmpeg -y -loglevel error -framerate 30 -i "$TMP/frames/f%05d.png" -c:v libvpx-vp9 -b:v 0 -crf 34 -row-mt 1 -pix_fmt yuv420p docs/media/demo.webm
magick "$TMP/frames/f00720.png" -quality 82 docs/media/poster.jpg
rm -rf "$TMP"
echo "docs/media updated"
