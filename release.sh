#!/bin/sh
# Builds a signed, notarized Oro DMG and zip for the version in VERSION.
# Needs a Developer ID Application certificate and a notarytool keychain
# profile, named by ORO_NOTARY_PROFILE (default "oro-notary").
set -e
cd "$(dirname "$0")"
version=$(cat VERSION)
profile=${ORO_NOTARY_PROFILE:-oro-notary}
identity=${ORO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}
[ -n "$identity" ] || { echo "No Developer ID Application certificate found." >&2; exit 1; }

ORO_INSTALL=0 ORO_SIGN_IDENTITY="$identity" ./build.sh
mkdir -p dist
rm -f "dist/Oro-$version.dmg" "dist/Oro-$version.zip"

# Notarize the app itself, so the zip download opens cleanly too.
ditto -c -k --keepParent Oro.app dist/notarize.zip
xcrun notarytool submit dist/notarize.zip --keychain-profile "$profile" --wait
rm dist/notarize.zip
xcrun stapler staple Oro.app
ditto -c -k --keepParent Oro.app "dist/Oro-$version.zip"

# DMG with the app and a shortcut to Applications.
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R Oro.app "$stage/"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Oro $version" -srcfolder "$stage" -format UDZO -quiet "dist/Oro-$version.dmg"
rm -rf "$stage"
codesign --sign "$identity" --timestamp "dist/Oro-$version.dmg"
xcrun notarytool submit "dist/Oro-$version.dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "dist/Oro-$version.dmg"

# The checks Oro's updater makes, so a release it would refuse stops here.
codesign --verify --deep --strict Oro.app
assessment=$(spctl -a -vv -t open --context context:primary-signature "dist/Oro-$version.dmg" 2>&1) || {
  echo "$assessment" >&2
  exit 1
}
echo "$assessment"
echo "$assessment" | grep -q 'source=Notarized Developer ID' || { echo "The DMG is not notarized." >&2; exit 1; }
echo "Ready: dist/Oro-$version.dmg and dist/Oro-$version.zip"
