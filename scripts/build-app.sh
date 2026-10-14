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

# The CLI, beside the dashboard. A Desktop shortcut for a game runs this, and
# finds the bundle by its identifier, so moving Amphora does not break one. The
# name has to differ from the dashboard's by more than case: this filesystem
# does not tell "amphora" and "Amphora" apart, and the copy would land on it.
swift build -c release --product amphora
cp "$(swift build -c release --show-bin-path)/amphora" "$app/Contents/MacOS/amphora-cli"
cp -R Sources/AmphoraApp/Resources/*.lproj "$app/Contents/Resources/"

# The icon, drawn by scripts/make-icon.swift; regenerate it if it is not there.
if [ ! -f Sources/AmphoraApp/Resources/Amphora.icns ]; then
    swift scripts/make-icon.swift
fi
cp Sources/AmphoraApp/Resources/Amphora.icns "$app/Contents/Resources/Amphora.icns"

# The licenses of what the binaries link, which the About screen opens.
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"

# The recipes this build knows about, so the app can apply one without a
# checkout beside it. Phase 4 replaces this with something updatable.
if [ -d "../amphora-recipes/recipes" ]; then
    mkdir -p "$app/Contents/Resources/recipes"
    cp ../amphora-recipes/recipes/*.yaml "$app/Contents/Resources/recipes/"
    echo "bundled $(ls ../amphora-recipes/recipes/*.yaml | wc -l | tr -d ' ') recipe(s)"
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Amphora</string>
  <key>CFBundleIdentifier</key><string>com.uzunnibrahim.amphora</string>
  <key>CFBundleName</key><string>Amphora</string>
  <key>CFBundleIconFile</key><string>Amphora</string>
  <key>CFBundleDisplayName</key><string>Amphora</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${version}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 İbrahim Uzun. All rights reserved.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app" >/dev/null
echo "$app ($version)"
