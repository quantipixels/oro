#!/bin/sh
# Builds Oro.app and installs it in /Applications.
# Signs with ORO_SIGN_IDENTITY if set, else an Apple Development certificate
# (which keeps macOS permissions across rebuilds), else ad hoc.
# ORO_INSTALL=0 skips installing; release.sh uses that.
set -e
cd "$(dirname "$0")"
version=$(cat VERSION)
# Colours and opacities live in Design.swift and Brand.swift (see
# Brand/design-system.html). Fail if a view sets one directly.
if find Sources -name '*.swift' ! -path Sources/Oro/Design.swift ! -path Sources/Oro/Brand.swift \
    -exec grep -nE 'Color\(|NSColor\(|\.opacity\([0-9.]|withAlphaComponent\([0-9.]|\.(white|black|red|green|blue|orange|pink|gray)\b' /dev/null {} + | grep .; then
  echo "Use a value from Design.swift or Brand.swift instead of the colour above." >&2
  exit 1
fi
# Chrome and Electron rebuild a text box's Accessibility object, so comparing two
# with CFEqual calls the same box different and the paste is refused. Fail if code
# outside Focus.swift does that instead of calling Focus.same(as:).
if find Sources -name '*.swift' ! -path Sources/Oro/Focus.swift -exec grep -nE 'CFEqual\(' /dev/null {} + | grep .; then
  echo "Compare text boxes with Focus.same(as:), not CFEqual." >&2
  exit 1
fi
swift build -c release
# macOS draws a binary's controls by the SDK it says it was built with (see Package.swift).
sdk=$(vtool -show-build .build/release/Oro | awk '$1 == "sdk" {print $2}')
if ! [ "${sdk%%.*}" -ge 26 ]; then
  echo "The binary says it was built with SDK '$sdk'; it needs 26 or later, or Oro gets the old controls." >&2
  exit 1
fi
rm -rf Oro.app
mkdir -p Oro.app/Contents/MacOS
cp .build/release/Oro Oro.app/Contents/MacOS/Oro
mkdir -p Oro.app/Contents/Resources
# The app shows these notes after updating and from What's New in the menu.
if [ -f "releases/$version.md" ]; then cp "releases/$version.md" Oro.app/Contents/Resources/WhatsNew.md; fi
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Bundle verified TinyASR weights (not committed to git; see Vendor/THIRD_PARTY_NOTICES.md).
tinyasr_commit=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
tinyasr_base_url="https://raw.githubusercontent.com/dkaraush/tinyasr/$tinyasr_commit/models"
tinyasr_cache=${ORO_TINYASR_DIR:-"$HOME/Library/Caches/Oro/tinyasr"}
mkdir -p "$tinyasr_cache" Oro.app/Contents/Resources/tinyasr
fetch_tinyasr() {
  name=$1
  gz_sha=$2
  file_sha=$3
  dest="$tinyasr_cache/$name"
  if [ -f "$dest" ]; then
    got_file=$(shasum -a 256 "$dest" | awk '{print $1}')
    if [ "$got_file" != "$file_sha" ]; then
      if [ -n "${ORO_TINYASR_DIR:-}" ]; then
        echo "SHA-256 mismatch for $dest: expected $file_sha, got $got_file" >&2
        exit 1
      fi
      rm -f "$dest"
    fi
  fi
  if [ ! -f "$dest" ]; then
    gz="$scratch/$name.gz"
    echo "Downloading $name..."
    curl -fsSL "$tinyasr_base_url/$name.gz" -o "$gz"
    got_gz=$(shasum -a 256 "$gz" | awk '{print $1}')
    if [ "$got_gz" != "$gz_sha" ]; then
      echo "SHA-256 mismatch for $name.gz: expected $gz_sha, got $got_gz" >&2
      exit 1
    fi
    gzip -dc "$gz" > "$dest.tmp"
    got_file=$(shasum -a 256 "$dest.tmp" | awk '{print $1}')
    if [ "$got_file" != "$file_sha" ]; then
      rm -f "$dest.tmp"
      echo "SHA-256 mismatch for $name: expected $file_sha, got $got_file" >&2
      exit 1
    fi
    mv "$dest.tmp" "$dest"
  fi
  cp "$dest" "Oro.app/Contents/Resources/tinyasr/$name"
}
fetch_tinyasr en-es-it-pt.tzf \
  7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20 \
  93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3
fetch_tinyasr silero_vad.onnx \
  4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13 \
  f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31
# The icon comes from Brand/AppIcon.png if present, otherwise from Brand.swift.
icon=$scratch/AppIcon.png
if [ -f Brand/AppIcon.png ]; then cp Brand/AppIcon.png "$icon"; else .build/release/Oro --make-icon "$icon"; fi
set=$scratch/AppIcon.iconset
mkdir -p "$set"
for px in 16 32 128 256 512; do
  sips -z $px $px "$icon" --out "$set/icon_${px}x${px}.png" >/dev/null
  sips -z $((px * 2)) $((px * 2)) "$icon" --out "$set/icon_${px}x${px}@2x.png" >/dev/null
done
iconutil -c icns "$set" -o Oro.app/Contents/Resources/AppIcon.icns
strip -x Oro.app/Contents/MacOS/Oro
cat > Oro.app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.quantipixels.oro</string>
  <key>CFBundleName</key><string>Oro</string>
  <key>CFBundleExecutable</key><string>Oro</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Oro listens only while you dictate.</string>
</dict></plist>
PLIST
identity=${ORO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}
if [ "$identity" = - ]; then identity=; fi
# An ad hoc signature can't carry a secure timestamp.
codesign --force --options runtime ${identity:+--timestamp} --entitlements Oro.entitlements --sign "${identity:--}" Oro.app
echo "Built $(pwd)/Oro.app ($version)"
[ "${ORO_INSTALL:-1}" = 0 ] && exit 0

# Install into /Applications, restarting Oro if it is running.
running=$(pgrep -x Oro || true)
[ -n "$running" ] && pkill -x Oro && sleep 1
rm -rf /Applications/Oro.app
cp -R Oro.app /Applications/Oro.app
echo "Installed /Applications/Oro.app"
[ -n "$running" ] && open /Applications/Oro.app
exit 0
