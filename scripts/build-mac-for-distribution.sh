#!/bin/zsh
# Builds the macOS app for people to download: the Release configuration, signed with a
# "Developer ID Application" certificate and a secure timestamp, and then checks the signature.
# The app still has to be notarized by Apple before it opens without a warning.
#
# The everyday build in README.md stays signed to run locally, so that anyone can build the app
# without a certificate. The certificate and its Team ID are read from the keychain and are not
# written in the repository.
#
# Usage: scripts/build-mac-for-distribution.sh [folder for the result]   (build/distribution if left out)
set -euo pipefail
cd "${0:A:h}/.."
output="${1:-build/distribution}"

# While a certificate is being renewed, the keychain holds the old one and the new one under the
# same name. Take the one that expires last, and name it by its SHA-1, which only it has.
# `-v` leaves out certificates that are expired or have no private key.
identity="" team="" latest_expiry=0
for sha1 in $(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ { print $2 }' | sort -u); do
  certificate=$(security find-certificate -a -c "Developer ID Application" -Z -p |
    awk -v wanted="$sha1" '/^SHA-1 hash:/ { found = ($3 == wanted) } found && /^-----BEGIN/, /^-----END/')
  expiry_text=$(openssl x509 -noout -enddate <<< "$certificate" | cut -d= -f2)
  expiry=$(LC_ALL=C date -j -u -f '%b %e %T %Y %Z' "$expiry_text" +%s)
  if (( expiry > latest_expiry )); then
    latest_expiry=$expiry
    identity=$sha1
    # The Team ID is the certificate's organizational unit.
    team=$(openssl x509 -noout -subject -nameopt multiline <<< "$certificate" | awk -F' = ' '/organizationalUnitName/ { print $2 }')
  fi
done
if [[ -z "$identity" || -z "$team" ]]; then
  print -u2 "No valid Developer ID Application certificate with its private key is in the keychain."
  exit 1
fi
print "Certificate valid until $(date -r $latest_expiry '+%Y-%m-%d')"

# Archiving, unlike a plain build, leaves out the entitlement that lets a debugger attach, which
# notarization refuses.
archive="$output/KaruwazaPDF.xcarchive"
rm -rf "$archive"
mkdir -p "$output"
xcodebuild -quiet -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$output/dd" -archivePath "$archive" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp archive

# Check what notarization asks for, so that a mistake shows here and not after the upload.
app="$archive/Products/Applications/Karuwaza PDF.app"
codesign --verify --deep --strict "$app"
signature=$(codesign -dvv "$app" 2>&1)
entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null)
[[ "$signature" == *"TeamIdentifier=$team"* ]] || { print -u2 "The Team ID is missing from the signature."; exit 1 }
[[ "$signature" == *"Timestamp="* ]] || { print -u2 "The signature has no secure timestamp."; exit 1 }
[[ "$signature" == *flags=*runtime* ]] || { print -u2 "The hardened runtime is off."; exit 1 }
[[ "$entitlements" == *com.apple.security.app-sandbox* ]] || { print -u2 "The sandbox entitlement is missing."; exit 1 }
[[ "$entitlements" != *get-task-allow* ]] || { print -u2 "The app still lets a debugger attach."; exit 1 }
print "Signed: $app"
