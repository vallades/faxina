#!/bin/bash
# Builds dist/Faxina.app for Apple silicon and Intel and signs it for this Mac.
# It is not notarized. FAXINA_SIGN_IDENTITY picks a certificate (default: ad hoc);
# with a real one, macOS keeps the folder permissions between builds.
set -euo pipefail
cd "$(dirname "$0")/.."

flags=(-c release --arch arm64 --arch x86_64)
swift build "${flags[@]}" --product FaxinaApp
products="$(swift build "${flags[@]}" --show-bin-path)"

# Files are replaced, never removed first.
app=dist/Faxina.app
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" .build/icon

# A rename: writing over the file could kill an app that is running from it.
cp -f "$products/FaxinaApp" .build/Faxina.new
mv -f .build/Faxina.new "$contents/MacOS/Faxina"
cp -f scripts/Info.plist "$contents/Info.plist"
for bundle in Faxina_FaxinaCore.bundle Faxina_FaxinaUI.bundle; do
    mkdir -p "$contents/Resources/$bundle"
    cp -Rf "$products/$bundle/." "$contents/Resources/$bundle/"
done

swift scripts/make-icon.swift Sources/FaxinaUI/Resources/art-broom.png .build/icon/AppIcon.iconset
iconutil --convert icns --output "$contents/Resources/AppIcon.icns" .build/icon/AppIcon.iconset

codesign --force --sign "${FAXINA_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Pronto: $app"
