#!/usr/bin/env bash
# Assembles and signs the test-only Accessibility driver, build/Fabric Test Driver.app (PN 4.2; ES 1.13.7;
# PLAN W0.7). The driver is never part of Fabric.app: it is its own LSUIElement bundle under the identity
# `Bundles.testdriver` of Packaging/Identity.plist (app.fabric.mac.testdriver).
#
# Usage: scripts/bundle-test-driver.sh [--configuration debug|release] [--output DIR] [--scratch-path DIR]
#                                      [--identity-plist FILE]
#
#   --configuration  SwiftPM configuration (default release)
#   --output DIR     where the bundle goes (default build/ in the repository)
#   --scratch-path   SwiftPM build folder (default FABRIC_SCRATCH_PATH, else SwiftPM's own)
#   --identity-plist Identity.plist to use (default Packaging/Identity.plist)
#
# Signing is scripts/bundle.sh's, called as `bundle.sh sign`: the owner's Apple Development identity named by
# SHA-1 in Identity.plist, never ad hoc, and the designated-requirement check (bundle identifier, `anchor apple
# generic`, the identity's leaf, the developer intermediate, no cdhash). That requirement is what macOS keys
# the driver's Accessibility grant to, so the owner grants it once and every rebuild keeps it.
#
# The last line of standard output is the path of the finished bundle.
# Exit status: 0 done, 1 refused or failed, 64 bad arguments.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="$REPO_ROOT/.tools/swiftpm-cache"
PRODUCT=FabricTestDriver

fail() { echo "bundle-test-driver.sh: $*" >&2; exit 1; }
usage() { echo "bundle-test-driver.sh: $*" >&2; exit 64; }

CONFIGURATION=release
OUTPUT="$REPO_ROOT/build"
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
IDENTITY_PLIST="$REPO_ROOT/Packaging/Identity.plist"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration) [[ $# -ge 2 ]] || usage "--configuration needs a value"; CONFIGURATION="$2"; shift 2 ;;
        --output) [[ $# -ge 2 ]] || usage "--output needs a folder"; OUTPUT="$2"; shift 2 ;;
        --scratch-path) [[ $# -ge 2 ]] || usage "--scratch-path needs a folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --identity-plist) [[ $# -ge 2 ]] || usage "--identity-plist needs a file"; IDENTITY_PLIST="$2"; shift 2 ;;
        *) usage "unknown argument $1" ;;
    esac
done
case "$CONFIGURATION" in debug | release) ;; *) usage "unknown configuration $CONFIGURATION" ;; esac
[[ -f "$IDENTITY_PLIST" ]] || usage "no Identity.plist at $IDENTITY_PLIST"

# identity_value KEY: one string of the `testdriver` entry of Identity.plist.
identity_value() {
    plutil -extract "Bundles.testdriver.$1" raw -o - "$IDENTITY_PLIST" 2>/dev/null \
        || fail "Identity.plist has no Bundles.testdriver.$1"
}
IDENTIFIER="$(identity_value BundleIdentifier)" || exit 1
BUNDLE_NAME="$(identity_value BundleName)" || exit 1
DISPLAY_NAME="$(identity_value DisplayName)" || exit 1
VERSION="$(plutil -extract ShortVersion raw -o - "$IDENTITY_PLIST" 2>/dev/null)" || fail "Identity.plist has no ShortVersion"
BUILD="$(plutil -extract BuildNumber raw -o - "$IDENTITY_PLIST" 2>/dev/null)" || fail "Identity.plist has no BuildNumber"

# 1. Build. WebRTC must be present for the package to evaluate, although the driver never links it.
"$SCRIPT_DIR/fetch-webrtc.sh" >/dev/null || fail "WebRTC is not available"
SWIFT_FLAGS=(-c "$CONFIGURATION" --cache-path "$SWIFTPM_CACHE")
[[ -n "$SCRATCH_PATH" ]] && SWIFT_FLAGS+=(--scratch-path "$SCRATCH_PATH")
(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --product "$PRODUCT" >&2) || fail "swift build --product $PRODUCT failed"
BIN_PATH="$(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)" || fail "cannot locate the build products"

# 2. Layout, assembled beside the target and moved into place only once signed and verified.
mkdir -p "$OUTPUT" || fail "cannot create $OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd -P)"
STAGING="$(mktemp -d "$OUTPUT/.staging-driver.XXXXXX")" || fail "cannot create a staging folder in $OUTPUT"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/$BUNDLE_NAME.app"
PLIST="$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/MacOS" || fail "cannot create the bundle folders"
cp "$BIN_PATH/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT" || fail "cannot copy the $PRODUCT executable"
plutil -create xml1 "$PLIST" \
    && plutil -insert CFBundleIdentifier -string "$IDENTIFIER" "$PLIST" \
    && plutil -insert CFBundleName -string "$BUNDLE_NAME" "$PLIST" \
    && plutil -insert CFBundleDisplayName -string "$DISPLAY_NAME" "$PLIST" \
    && plutil -insert CFBundleExecutable -string "$PRODUCT" "$PLIST" \
    && plutil -insert CFBundlePackageType -string APPL "$PLIST" \
    && plutil -insert CFBundleShortVersionString -string "$VERSION" "$PLIST" \
    && plutil -insert CFBundleVersion -string "$BUILD" "$PLIST" \
    && plutil -insert CFBundleInfoDictionaryVersion -string 6.0 "$PLIST" \
    && plutil -insert LSMinimumSystemVersion -string 26.0 "$PLIST" \
    && plutil -insert LSUIElement -bool true "$PLIST" \
    || fail "cannot render $PLIST"
plutil -lint -s "$PLIST" || fail "$PLIST does not lint"

# 3. Sign and verify with bundle.sh's one signing rule.
"$SCRIPT_DIR/bundle.sh" sign "$APP" --identity-plist "$IDENTITY_PLIST" >&2 || fail "bundle.sh sign refused $APP"

FINAL="$OUTPUT/$BUNDLE_NAME.app"
rm -rf "$FINAL" && mv "$APP" "$FINAL" || fail "cannot move the bundle to $FINAL"
echo "$FINAL"
