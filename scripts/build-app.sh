#!/bin/sh
# Builds dist/Amphora.app from the AmphoraApp product: release binary, Info.plist,
# localizations, ad-hoc signature. Double-clickable; nothing is notarized.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"

swift build -c release --product AmphoraApp
bin="$(swift build -c release --show-bin-path)/AmphoraApp"
version=$(sed -n 's/.*static let current = "\(.*\)"/\1/p' Sources/AmphoraKit/Doctor/DoctorReport.swift)

app="dist/Amphora.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Amphora"
cp -R Sources/AmphoraApp/Resources/*.lproj "$app/Contents/Resources/"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Amphora</string>
  <key>CFBundleIdentifier</key><string>local.amphora.dashboard</string>
  <key>CFBundleName</key><string>Amphora</string>
  <key>CFBundleDisplayName</key><string>Amphora</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${version}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$app" >/dev/null
echo "$app ($version)"
