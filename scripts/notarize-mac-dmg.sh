#!/bin/zsh
# Makes the disk image that people download, from the app that build-mac-for-distribution.sh signed:
# has Apple notarize the app, puts it in a disk image beside a link to the Applications folder, and
# has the disk image notarized as well.
#
# Both get their notarization ticket attached. The disk image then opens without a warning, and so
# does the app copied out of it, even on a Mac that is not connected to the internet.
#
# This sends the app to Apple's notary service. It publishes nothing.
#
# Usage: scripts/notarize-mac-dmg.sh [folder of the signed app] [notarytool keychain profile]
#        (build/distribution and karuwaza-notary if left out)
# The profile is made once, with `xcrun notarytool store-credentials`.
set -euo pipefail
cd "${0:A:h}/.."
output="${1:-build/distribution}"
profile="${2:-karuwaza-notary}"
signed_app="$output/KaruwazaPDF.xcarchive/Products/Applications/Karuwaza PDF.app"
[[ -d "$signed_app" ]] || { print -u2 "Run scripts/build-mac-for-distribution.sh first."; exit 1 }

# Work on a copy, on the startup disk: on some external disks macOS keeps extra "._" files, which
# would end up in the disk image.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
contents="$work/contents"
app="$contents/Karuwaza PDF.app"
mkdir "$contents"
ditto "$signed_app" "$app"

# Sends one file and waits for the answer. notarytool ends without an error even when Apple refuses
# the file, so read the status, and show Apple's reasons.
notarize() {
  local answer id
  answer=$(xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json)
  id=$(plutil -extract id raw -o - - <<< "$answer")
  if [[ "$(plutil -extract status raw -o - - <<< "$answer")" != Accepted ]]; then
    xcrun notarytool log "$id" --keychain-profile "$profile" >&2
    print -u2 "Apple did not notarize ${1:t}."
    exit 1
  fi
  print "Notarized ${1:t} ($id)"
}

# notarytool takes no bare app, only an archive of it. The ticket goes on the app itself.
ditto -c -k --keepParent "$app" "$work/KaruwazaPDF.zip"
notarize "$work/KaruwazaPDF.zip"
xcrun stapler staple -q "$app"

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
disk_image="$work/Karuwaza-PDF-$version.dmg"
ln -s /Applications "$contents/Applications"
hdiutil create -quiet -volname "Karuwaza PDF" -srcfolder "$contents" -fs HFS+ -format UDZO "$disk_image"

# Sign the disk image with the certificate that signed the app, named by its SHA-1.
(cd "$work" && codesign -d --extract-certificates "$app" 2>/dev/null)
identity=$(openssl x509 -inform der -in "$work/codesign0" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
codesign --sign "$identity" --timestamp "$disk_image"
notarize "$disk_image"
xcrun stapler staple -q "$disk_image"

# Ask macOS what it will say to the person who opens them.
spctl --assess --type open --context context:primary-signature "$disk_image"
spctl --assess --type execute "$app"
ditto "$disk_image" "$output/${disk_image:t}"
print "Ready: $output/${disk_image:t}"
shasum -a 256 "$output/${disk_image:t}"
