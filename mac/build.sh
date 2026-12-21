#!/bin/bash
# Builds "Mad Libs NDI.app" and installs it in /Applications (quitting and
# reopening it if it's running). Needs Xcode or the Command Line Tools.
# The NDI runtime is loaded when the app opens (install NDI Tools for Mac).
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Mad Libs NDI.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Apple silicon always; Intel too if this Mac's tools can build it.
built=()
for arch in arm64 x86_64; do
  if clang -O2 -target $arch-apple-macos13 -c ndi.c -o build/ndi-$arch.o &&
     swiftc -O -target $arch-apple-macos13 -import-objc-header ndi.h MadLibsNDI.swift build/ndi-$arch.o \
       -framework AppKit -framework WebKit -framework ScreenCaptureKit -framework Accelerate -framework CoreMedia -o build/app-$arch 2>build/err-$arch.txt; then
    built+=(build/app-$arch)
  elif [ $arch = arm64 ]; then cat build/err-$arch.txt; exit 1
  else echo "(Skipped the Intel build: these build tools can't make one.)"; fi
done
lipo -create "${built[@]}" -output "$APP/Contents/MacOS/Mad Libs NDI"

# Offline copy of the site, used if there's no internet when the app opens.
cp -R ../public "$APP/Contents/Resources/site"

# App icon from the site's icon.
ICONSET=build/AppIcon.iconset && mkdir -p $ICONSET
for s in 16 32 128 256 512; do
  sips -z $s $s ../public/icon.png --out $ICONSET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) ../public/icon.png --out $ICONSET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICONSET -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Mad Libs NDI</string>
  <key>CFBundleDisplayName</key><string>Mad Libs NDI</string>
  <key>CFBundleExecutable</key><string>Mad Libs NDI</string>
  <key>CFBundleIdentifier</key><string>local.ccv-madlibs.ndi</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Sends the lyrics over NDI to ProPresenter on your network.</string>
  <key>NSBonjourServices</key><array><string>_ndi._tcp</string></array>
</dict></plist>
PLIST

# Signed for this Mac only. The fixed requirement (just the app's id) lets macOS
# keep the Screen Recording permission from one build to the next; without it,
# every rebuild looks like a new app and the permission has to be given again.
codesign --force --deep -s - -r='designated => identifier "local.ccv-madlibs.ndi"' "$APP"
rm -rf build/*.o build/app-* build/err-*.txt $ICONSET

# Put it in Applications, so there's one copy and it opens from Launchpad,
# Spotlight and the Dock like any other app. (Pass --no-install to skip.)
DEST="/Applications/Mad Libs NDI.app"
if [ "${1:-}" = "--no-install" ]; then
  echo "Built: mac/$APP"
elif [ -w /Applications ]; then
  running=$(pgrep -f "Mad Libs NDI.app/Contents/MacOS/Mad Libs NDI" || true)
  if [ -n "$running" ]; then
    osascript -e 'tell application id "local.ccv-madlibs.ndi" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "Mad Libs NDI.app/Contents/MacOS/Mad Libs NDI" >/dev/null || break; sleep 0.5; done
  fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  rm -rf "$APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
  echo "Installed: $DEST"
  if [ -n "$running" ]; then open "$DEST"; echo "Reopened it from Applications."; fi
else
  echo "Built: mac/$APP (couldn't write to /Applications: drag it there yourself)"
fi
