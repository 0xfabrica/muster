#!/bin/sh
# Resources/AppIcon-1024.png → Resources/AppIcon.icns (all the sizes macOS asks for).
set -eu
cd "$(dirname "$0")/.."

source=Resources/AppIcon-1024.png
[ -f "$source" ] || { echo "Missing $source (see Resources/README.md)"; exit 1; }

iconset=$(mktemp -d)/AppIcon.iconset
trap 'rm -rf "$(dirname "$iconset")"' EXIT
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
