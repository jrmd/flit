#!/bin/bash
# Build, sign, notarize, and Sparkle-sign a Flit release locally; pass --publish to upload to R2.
# Overridable from the environment: DEVELOPMENT_TEAM, DEVELOPER_ID, NOTARY_PROFILE,
# SPARKLE_ACCOUNT, R2_BUCKET, RELEASE_BASE_URL, and ALLOW_ANY_BRANCH=1.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUCKET="${R2_BUCKET:-flit-releases}"
BASE_URL="${RELEASE_BASE_URL:-https://updates.flit.bonusobjective.com}"
PROFILE="${NOTARY_PROFILE:-murmur}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-flit}"
TEAM="${DEVELOPMENT_TEAM:-DQG6RVCCWV}"
IDENTITY="${DEVELOPER_ID:-Developer ID Application: Jerome Duncan (DQG6RVCCWV)}"
PUBLISH=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --publish) PUBLISH=true; shift ;;
        *) echo "Usage: Packaging/release.sh [--publish]" >&2; exit 1 ;;
    esac
done

BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)
if [[ "${ALLOW_ANY_BRANCH:-0}" != 1 && "$BRANCH" != main ]]; then
    echo "Refusing to build a release from branch '$BRANCH'. Switch to 'main' or set ALLOW_ANY_BRANCH=1." >&2
    exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/project/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$ROOT/project/Info.plist")
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[0-9]+$ ]] || {
    echo "Set a numeric version (X.Y.Z) and build in project/Info.plist." >&2
    exit 1
}

swift test --package-path "$ROOT"

OUT="$ROOT/build/releases/$VERSION-$BUILD"
[[ ! -e "$OUT" ]] || { echo "Release directory already exists: $OUT" >&2; exit 1; }

command -v xcodegen >/dev/null
command -v wrangler >/dev/null
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null

mkdir -p "$OUT"
ARCHIVE="$OUT/Flit.xcarchive"
APP="$ARCHIVE/Products/Applications/Flit.app"
ZIP="Flit-$VERSION-$BUILD.zip"

xcodegen generate --spec "$ROOT/project.yml"
xcodebuild -project "$ROOT/Flit.xcodeproj" -scheme FlitApp -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$ROOT/build/DerivedData" \
    -archivePath "$ARCHIVE" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM" archive

# Verify bundled resources are at top level of Contents/Resources
echo "[Flit] Checking Contents/Resources..."
ls "$APP/Contents/Resources" | head -n 20
test -f "$APP/Contents/Resources/AppIcon.icns" || { echo "Missing AppIcon.icns in bundle!" >&2; exit 1; }
test -f "$APP/Contents/Resources/logo-128.png" || { echo "Missing logo-128.png in bundle!" >&2; exit 1; }
test -f "$APP/Contents/Resources/menubar-template@2x.png" || { echo "Missing menubar-template@2x.png in bundle!" >&2; exit 1; }

# Sign Sparkle helpers inside-out before signing the framework and host app.
SPARKLE_FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$SPARKLE_FRAMEWORK/Versions/B"
for XPC in "$SPARKLE_VERSION"/XPCServices/*.xpc; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$XPC"
done
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_VERSION/Updater.app"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_VERSION/Autoupdate"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_FRAMEWORK"
codesign --force --options runtime --timestamp --entitlements "$ROOT/Packaging/Flit.entitlements" --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/notary.zip"
xcrun notarytool submit "$OUT/notary.zip" --keychain-profile "$PROFILE" --wait --output-format json > "$OUT/notary-result.json"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print("Notarization:", r.get("status"), "submission", r.get("id")); sys.exit(0 if r.get("status") == "Accepted" else 1)' "$OUT/notary-result.json"

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

mkdir "$OUT/feed"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/feed/$ZIP"
rm "$OUT/notary.zip"

SPARKLE="$ROOT/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
HTTP_CODE=$(curl -sS -L -o "$OUT/existing-appcast.xml" -w '%{http_code}' "$BASE_URL/appcast.xml")
case "$HTTP_CODE" in
    200) cp "$OUT/existing-appcast.xml" "$OUT/feed/appcast.xml" ;;
    404) rm -f "$OUT/existing-appcast.xml" ;;
    *) echo "Cannot retrieve current appcast (HTTP $HTTP_CODE)" >&2; exit 1 ;;
esac

if [[ -f "$OUT/feed/appcast.xml" ]]; then
    python3 - "$OUT/feed/appcast.xml" "$BUILD" <<'PY'
import sys, xml.etree.ElementTree as ET
NS = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
tree = ET.parse(sys.argv[1])
target = int(sys.argv[2])
versions = []
for item in tree.findall("./channel/item"):
    v = item.findtext("sparkle:version", namespaces=NS)
    if v is None:
        enc = item.find("enclosure")
        if enc is not None:
            v = enc.attrib.get(f"{{{NS['sparkle']}}}version")
    if v is not None and v.isdigit():
        versions.append(int(v))
if target in versions:
    sys.exit(f"Build {target} is already in the appcast; increment CFBundleVersion.")
if versions and target <= max(versions):
    sys.exit(f"Build {target} must be greater than the highest build ({max(versions)}) already in the appcast.")
PY
fi

"$SPARKLE" --account "$SPARKLE_ACCOUNT" --download-url-prefix "$BASE_URL/" --versions "$BUILD" --maximum-versions 0 --maximum-deltas 0 "$OUT/feed"

echo "Release prepared in $OUT/feed"
echo "Versioned archive: $BASE_URL/$ZIP"

if $PUBLISH; then
    HTTP_CODE=$(curl -sS -L -o /dev/null -w '%{http_code}' "$BASE_URL/$ZIP?preflight=$(date +%s)-$$")
    [[ "$HTTP_CODE" == 404 ]] || { echo "Refusing to overwrite release archive (HTTP $HTTP_CODE)." >&2; exit 1; }
    wrangler r2 object put "$BUCKET/$ZIP" --remote --file "$OUT/feed/$ZIP" --content-type application/zip --cache-control 'public, max-age=31536000, immutable'
    wrangler r2 object put "$BUCKET/Flit-latest.zip" --remote --file "$OUT/feed/$ZIP" --content-type application/zip --cache-control 'no-cache, max-age=0, must-revalidate'
    wrangler r2 object put "$BUCKET/appcast.xml" --remote --file "$OUT/feed/appcast.xml" --content-type 'application/xml; charset=utf-8' --cache-control 'no-cache, max-age=0, must-revalidate'
    echo "Published $BASE_URL/appcast.xml"
fi
