#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")" && pwd)"
destination="${1:-$root/build}"
staging="$(mktemp -d "${TMPDIR:-/tmp}/cooler8pro-build.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT

name="红魔散热器控制.app"
app="$staging/$name"
mkdir -p "$app/Contents/"{MacOS,Resources} "$destination"
cp "$root/Info.plist" "$app/Contents/"
cp "$root/Resources/Cooler.icns" "$app/Contents/Resources/"
sdk="$(xcrun --sdk macosx --show-sdk-path)"

for arch in arm64 x86_64; do
    xcrun --sdk macosx clang -O2 -target "$arch-apple-macosx14.0" -isysroot "$sdk" -c \
        "$root/Sources/CPUTemperature.c" -o "$staging/temperature-$arch.o"
    xcrun --sdk macosx swiftc -O -warnings-as-errors -target "$arch-apple-macosx14.0" -sdk "$sdk" \
        -import-objc-header "$root/Sources/CPUTemperature.h" "$staging/temperature-$arch.o" -framework IOKit \
        "$root"/Sources/*.swift -o "$staging/Cooler8Pro-$arch"
done
xcrun lipo -create "$staging/Cooler8Pro-arm64" "$staging/Cooler8Pro-x86_64" \
    -output "$app/Contents/MacOS/Cooler8Pro"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

# Replace the old bundle as a whole so no resources outlive their signature.
incoming="$(mktemp -d "$destination/.cooler-build.XXXXXX")"
trap 'rm -rf -- "$staging" "$incoming"' EXIT
ditto --norsrc "$app" "$incoming/$name"
codesign --verify --strict "$incoming/$name"
if [ -e "$destination/$name" ]; then
    mv -- "$destination/$name" "$incoming/previous.app"
fi
if ! mv -- "$incoming/$name" "$destination/$name"; then
    if [ -e "$incoming/previous.app" ]; then
        mv -- "$incoming/previous.app" "$destination/$name"
    fi
    exit 1
fi
printf '%s\n' "$destination/$name"
