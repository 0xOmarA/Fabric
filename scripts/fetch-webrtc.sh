#!/usr/bin/env bash
# Downloads the Google WebRTC M154 XCFramework, verifies its SHA-256 and unpacks it to
# .tools/vendor/WebRTC.xcframework (BB 1.4, F10). A no-op when the framework is already present.
#
# SwiftPM's own download of a URL binary target stalled in this environment (BB F10), so the manifest uses
# a path binary target and this script is the only place that fetches it.
#
# Overrides, used by the tests of this script and by nothing else:
#   FABRIC_WEBRTC_URL     archive location (any scheme curl understands, including file://)
#   FABRIC_WEBRTC_SHA256  expected digest of the archive
#   FABRIC_WEBRTC_DEST    directory that receives WebRTC.xcframework
set -euo pipefail

readonly default_url="https://github.com/stasel/WebRTC/releases/download/154.0.0/WebRTC-M154.xcframework.zip"
readonly default_sha256="a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
url="${FABRIC_WEBRTC_URL:-$default_url}"
expected_sha256="${FABRIC_WEBRTC_SHA256:-$default_sha256}"
dest_dir="${FABRIC_WEBRTC_DEST:-$repo_root/.tools/vendor}"
framework="$dest_dir/WebRTC.xcframework"

if [[ -d "$framework" ]]; then
    exit 0
fi

mkdir -p "$dest_dir"
scratch="$(mktemp -d "$dest_dir/.fetch.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

archive="$scratch/WebRTC.xcframework.zip"
echo "fetch-webrtc: downloading $url" >&2
curl --fail --silent --show-error --location --retry 3 --output "$archive" "$url"

actual_sha256="$(shasum -a 256 "$archive" | awk '{print $1}')"
if [[ "$actual_sha256" != "$expected_sha256" ]]; then
    echo "fetch-webrtc: SHA-256 mismatch: expected $expected_sha256, got $actual_sha256" >&2
    exit 1
fi

unpacked="$scratch/unpacked"
mkdir -p "$unpacked"
unzip -q "$archive" -d "$unpacked"
if [[ ! -d "$unpacked/WebRTC.xcframework" ]]; then
    echo "fetch-webrtc: the archive holds no WebRTC.xcframework" >&2
    exit 1
fi

mv "$unpacked/WebRTC.xcframework" "$framework"
echo "fetch-webrtc: installed $framework" >&2
