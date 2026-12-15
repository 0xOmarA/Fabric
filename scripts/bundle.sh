#!/usr/bin/env bash
# The one script that assembles and signs Fabric bundles (backbone 1.4, 1.4.1; PN 1.2.1, 1.2.2; ES 1.12).
# App-side steps come from scripts/bundle-app.sh, which this script sources and which never signs.
#
# Usage:
#   scripts/bundle.sh [assemble] [options]       assemble, sign and verify one bundle (the default command)
#   scripts/bundle.sh agent-plist --output FILE [--channel C | --suite platform] [--identity-plist FILE]
#                                                render the launch-agent plist alone and check it
#   scripts/bundle.sh sign APP [--test-bundle --sign adhoc | --debuggable] [--identity-plist FILE]
#                                                sign an existing bundle inside out, then verify it
#   scripts/bundle.sh verify APP [--test-bundle | --debuggable] [--identity-plist FILE]
#                                                the post-signing checks alone
#
# Options:
#   --channel release|development  the identity of a real bundle, required for one (`assemble` without --suite
#                                  refuses to start without it: every build the owner has is release, and a bundle
#                                  of the other channel is another app to macOS, with its own sign-in, device,
#                                  notification permission and background part), compiled into it as BuildIdentity's channel (FABRIC_BUILD_CHANNEL in
#                                  the environment of this script's own `swift build`, which Package.swift turns into
#                                  a compiler setting; no file is rewritten); ignored with --suite:
#                                  a suite bundle is compiled as the tests channel, the default one, and named by
#                                  Identity.plist's `tests` entry (app.fabric.mac.tests), or `platform` for
#                                  --suite platform, so no test copy shares a name with a real identity
#   --configuration debug|release  SwiftPM configuration (default release)
#   --suite gui|platform|keychain|bench
#                                  assemble for an opt-in test suite: Info.plist gains FabricTestSuite, which is
#                                  what lets the roles honour the test-suite arguments of backbone 1.4.1, and claims no
#                                  URL scheme (not even the sign-in callback) and no document type, so LaunchServices
#                                  never chooses a test copy for a link or a file (app_strip_suite_claims);
#                                  `gui` also declares LSUIElement, so a launch never brings the copy forward
#                                  (app_mark_suite_accessory);
#                                  `platform` bundles the FabricPlatformProbe executable as Contents/MacOS/Fabric
#                                  under app.fabric.mac.platformtest (PLAN W0.7)
#   --test-bundle                  a unit-test bundle whose secret store is EphemeralSecretStore: only these may
#                                  be signed ad hoc
#   --sign identity|adhoc          identity (default): the Apple Development identity named by SHA-1 in
#                                  Identity.plist; adhoc only together with --test-bundle
#   --debuggable                   a gui-suite bundle whose hardened app also carries
#                                  com.apple.security.get-task-allow, so heap and sample can read its agent (BB-A28's
#                                  bundle variant, CR-W12-88); refused for every other bundle, and `sign` and `verify`
#                                  take it only for a bundle whose Info.plist says FabricTestSuite gui
#   --audit                        also assemble build/FabricAudit.app (own identifier, OSLogPreferences)
#   --output DIR                   where bundles go (default build/ in the repository)
#   --scratch-path DIR             SwiftPM build folder (default FABRIC_SCRATCH_PATH, else SwiftPM's own)
#   --skip-build                   assemble a debug gui suite from current products in the SwiftPM build folder
#   --identity-plist FILE          Identity.plist to use (default Packaging/Identity.plist)
#
# Refusals (exit 1) happen before anything is built: ad-hoc signing without --test-bundle, --test-bundle for a
# suite bundle, --debuggable for anything but a gui-suite bundle, and a signing identity that
# `security find-identity -v -p codesigning` does not list as a valid Apple Development identity (an untrusted or
# self-signed certificate is never valid there). After signing, `codesign -dr -` must show the bundle identifier,
# `anchor apple generic`, the identity's leaf common name and the developer intermediate's marker, and no `cdhash`,
# otherwise the bundle is removed and the run fails. An app signed with the identity carries the hardened runtime and
# exactly the entitlements of Packaging/Fabric.entitlements (no disable-library-validation, probe AA-P5), plus
# get-task-allow when --debuggable; an ad-hoc unit-test bundle's app is not hardened (CR-W12-58, CR-W12-88).
#
# The last line of standard output of `assemble` is the path of the finished bundle.
# Exit status: 0 done, 1 refused or failed, 64 bad arguments.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="$REPO_ROOT/.tools/swiftpm-cache"
TEMPLATE="$REPO_ROOT/Packaging/agent.plist.template"
ENTITLEMENTS="$REPO_ROOT/Packaging/Fabric.entitlements"
BUILD_IDENTITY="$REPO_ROOT/Sources/FabricCore/Paths/BuildIdentity.swift"
DEVELOPER_MARKER='certificate 1[field.1.2.840.113635.100.6.2.1]'

# shellcheck source=bundle-app.sh
source "$SCRIPT_DIR/bundle-app.sh"

fail() { echo "bundle.sh: $*" >&2; exit 1; }
usage() { echo "bundle.sh: $*" >&2; exit 64; }

COMMAND=assemble
case "${1:-}" in
    assemble | agent-plist | sign | verify) COMMAND="$1"; shift ;;
esac
TARGET_APP=""
if [[ "$COMMAND" == sign || "$COMMAND" == verify ]]; then
    [[ $# -ge 1 && "$1" != --* ]] || usage "$COMMAND needs a bundle path"
    TARGET_APP="$1"; shift
fi

CHANNEL=""
CONFIGURATION=release
SUITE=""
TEST_BUNDLE=0
SIGN_MODE=identity
DEBUGGABLE=0
AUDIT=0
OUTPUT="$REPO_ROOT/build"
OUTPUT_FILE=""
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
SKIP_BUILD=0
IDENTITY_PLIST="$REPO_ROOT/Packaging/Identity.plist"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --channel) [[ $# -ge 2 ]] || usage "--channel needs a value"; CHANNEL="$2"; shift 2 ;;
        --configuration) [[ $# -ge 2 ]] || usage "--configuration needs a value"; CONFIGURATION="$2"; shift 2 ;;
        --suite) [[ $# -ge 2 ]] || usage "--suite needs a value"; SUITE="$2"; shift 2 ;;
        --test-bundle) TEST_BUNDLE=1; shift ;;
        --sign) [[ $# -ge 2 ]] || usage "--sign needs a value"; SIGN_MODE="$2"; shift 2 ;;
        --debuggable) DEBUGGABLE=1; shift ;;
        --audit) AUDIT=1; shift ;;
        --output)
            [[ $# -ge 2 ]] || usage "--output needs a value"
            if [[ "$COMMAND" == agent-plist ]]; then OUTPUT_FILE="$2"; else OUTPUT="$2"; fi
            shift 2 ;;
        --scratch-path) [[ $# -ge 2 ]] || usage "--scratch-path needs a folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --identity-plist) [[ $# -ge 2 ]] || usage "--identity-plist needs a file"; IDENTITY_PLIST="$2"; shift 2 ;;
        *) usage "unknown argument $1" ;;
    esac
done
[[ $SKIP_BUILD -eq 0 || ( "$COMMAND" == assemble && "$SUITE" == gui && "$CONFIGURATION" == debug ) ]] \
    || usage "--skip-build requires assemble --suite gui --configuration debug"

# The channel as given: a real bundle's assembly needs it named (refused below); the other commands and the suites
# read development when none is given, as before.
NAMED_CHANNEL="$CHANNEL"
[[ -n "$CHANNEL" ]] || CHANNEL=development
case "$CHANNEL" in release | development) ;; *) usage "unknown channel $CHANNEL" ;; esac
case "$CONFIGURATION" in debug | release) ;; *) usage "unknown configuration $CONFIGURATION" ;; esac
case "$SUITE" in "" | gui | platform | keychain | bench) ;; *) usage "unknown suite $SUITE" ;; esac
case "$SIGN_MODE" in identity | adhoc) ;; *) usage "unknown signing mode $SIGN_MODE" ;; esac
[[ -f "$IDENTITY_PLIST" ]] || usage "no Identity.plist at $IDENTITY_PLIST"
# The entry of Identity.plist's `Bundles` the bundle is named by: the channel's for a real bundle, `tests` for a suite
# bundle, and PN's scratch identifier for the platform suite.
case "$SUITE" in
    "") IDENTITY_KEY="$CHANNEL" ;;
    platform) IDENTITY_KEY=platform ;;
    *) IDENTITY_KEY=tests ;;
esac

# 1. Refusals that need nothing built (backbone 1.4; PN 1.2.2; EI K10).
if [[ "$SIGN_MODE" == adhoc && $TEST_BUNDLE -eq 0 ]]; then
    fail "ad-hoc signing is refused outside --test-bundle: it breaks notification permission and Keychain access"
fi
if [[ $TEST_BUNDLE -eq 1 && -n "$SUITE" ]]; then
    fail "--test-bundle is for unit-test bundles only; a $SUITE suite bundle is a real bundle"
fi
# --debuggable: only a gui-suite bundle signed with the identity, named by --suite for `assemble` and by the bundle's
# own Info.plist for `sign` and `verify`. get-task-allow opens the process to any debugger, so a production bundle,
# an ad-hoc unit-test bundle (not hardened, so readable already), the secrets-audit bundle and every other suite
# bundle are refused it.
if [[ $DEBUGGABLE -eq 1 ]]; then
    DEBUGGABLE_SUITE=""
    case "$COMMAND" in
        assemble) DEBUGGABLE_SUITE="$SUITE" ;;
        sign | verify) DEBUGGABLE_SUITE="$(plutil -extract FabricTestSuite raw -o - "$TARGET_APP/Contents/Info.plist" 2>/dev/null)" ;;
    esac
    [[ "$DEBUGGABLE_SUITE" == gui && $TEST_BUNDLE -eq 0 && $AUDIT -eq 0 ]] \
        || fail "--debuggable is for gui-suite bundles only: get-task-allow lets any debugger read the process, which no production, unit-test or other suite bundle may carry"
fi
# A real bundle (no --suite) is never named by a default channel: one assembled as the wrong channel is another app to
# macOS (a new sign-in and device on the owner's server, a notification-permission prompt, every message notified twice).
if [[ "$COMMAND" == assemble && -z "$SUITE" && -z "$NAMED_CHANNEL" ]]; then
    usage "a real bundle (no --suite) needs its channel named: --channel release for the owner's app (app.fabric.mac, \"Fabric\"), or --channel development for Fabric Dev (app.fabric.mac.dev); nothing was built"
fi

# resolve_identity: sets SIGNING_SHA1 and SIGNING_NAME from Identity.plist, or refuses the identity.
resolve_identity() {
    local listing line
    SIGNING_SHA1="$(plutil -extract SigningIdentity raw -o - "$IDENTITY_PLIST" 2>/dev/null)" \
        || fail "Identity.plist names no SigningIdentity"
    if [[ -z "$SIGNING_SHA1" ]]; then
        SIGNING_SHA1="${FABRIC_SIGNING_IDENTITY:-}"
        if [[ -z "$SIGNING_SHA1" && -f "$HOME/.config/fabric/signing-identity" ]]; then
            SIGNING_SHA1="$(cat "$HOME/.config/fabric/signing-identity")"
        fi
        [[ -n "$SIGNING_SHA1" ]] || fail "Set FABRIC_SIGNING_IDENTITY to your certificate fingerprint or save it in ~/.config/fabric/signing-identity"
    fi
    [[ "$SIGNING_SHA1" =~ ^[0-9A-Fa-f]{40}$ ]] || fail "SigningIdentity $SIGNING_SHA1 is not a SHA-1 fingerprint"
    listing="$(security find-identity -v -p codesigning 2>/dev/null)" || fail "security find-identity failed"
    line="$(printf '%s\n' "$listing" | grep -i " $SIGNING_SHA1 ")"
    [[ -n "$line" ]] || fail "identity $SIGNING_SHA1 is not a valid code-signing identity in the keychain; an untrusted or self-signed certificate is never valid and is refused (EI K10)"
    SIGNING_NAME="$(printf '%s\n' "$line" | sed -E 's/^[^"]*"(.*)"[^"]*$/\1/')"
    case "$SIGNING_NAME" in
        "Apple Development: "*) ;;
        *) fail "identity \"$SIGNING_NAME\" is not an Apple Development identity; only that one signing rule exists (backbone 1.4)" ;;
    esac
}
SIGNING_SHA1=""
SIGNING_NAME=""
# An ad-hoc signature is acceptable only for a unit-test bundle: signed so with `--test-bundle --sign adhoc`,
# or found so by `verify --test-bundle`.
ACCEPT_ADHOC=0
[[ $TEST_BUNDLE -eq 1 && ( "$SIGN_MODE" == adhoc || "$COMMAND" == verify ) ]] && ACCEPT_ADHOC=1
if [[ "$COMMAND" == assemble || ( "$COMMAND" == sign && "$SIGN_MODE" == identity ) ]]; then
    resolve_identity
fi

# build_channel: the channel BuildIdentity.swift is compiled as: the --channel of a real bundle (no --suite), and the
# checked-in tests channel for every suite bundle, so nothing a test builds is compiled under a real identity's names.
build_channel() {
    if [[ -n "$SUITE" ]]; then
        echo tests
    else
        echo "$CHANNEL"
    fi
}

# check_checked_in_identity FILE: BuildIdentity.swift names the tests channel and excludes the benchmarks by default,
# as checked in. No script rewrites it any more; a file an older bundle.sh left switched when it was stopped is refused
# rather than compiled into a bundle of the wrong channel.
check_checked_in_identity() {
    local file="$1"
    [[ "$(grep -c '^    package static let channel: Channel = \.tests$' "$file")" == 1 ]] \
        || fail "$file does not name the checked-in tests channel; restore it (git checkout -- $file) before assembling"
    [[ "$(grep -c '^    package static let benchmarks: BenchmarkSupport = \.excluded$' "$file")" == 1 ]] \
        || fail "$file does not exclude the benchmarks as checked in; restore it before assembling"
}

# build_environment SUITE CHANNEL: the variables this script's own `swift build` commands run with, one per line:
# FABRIC_BUILD_CHANNEL is `build_channel`'s answer, which Package.swift compiles into FabricCore as BuildIdentity's
# channel, and FABRIC_BUILD_BENCHMARKS is `included` for the bench suite only. They are given to each command alone
# (`env`), never exported, so nothing else this script starts and nothing after it is built with them.
build_environment() {
    local suite="$1" channel="$2"
    case "$channel" in release | development | tests) ;; *) fail "unknown build channel $channel" ;; esac
    echo "FABRIC_BUILD_CHANNEL=$channel"
    if [[ "$suite" == bench ]]; then
        echo "FABRIC_BUILD_BENCHMARKS=included"
    else
        echo "FABRIC_BUILD_BENCHMARKS=excluded"
    fi
}

# check_compiled_channel EXECUTABLE CHANNEL: the executable's BuildIdentity.channel getter returns CHANNEL's case, read
# from its code (scripts/lib/compiled-channel.py); a product that does not link the getter (the platform probe) is
# passed only when it holds no getter at all.
check_compiled_channel() {
    local executable="$1" channel="$2" compiled
    compiled="$(/usr/bin/python3 "$SCRIPT_DIR/lib/compiled-channel.py" "$executable" "$REPO_ROOT")" \
        || fail "cannot read the compiled channel of $executable"
    [[ "$compiled" == "$channel" || ( "$compiled" == absent && "$PRODUCT" != Fabric ) ]] \
        || fail "$executable was compiled as the $compiled channel, not $channel"
}

# render_agent_plist FILE IDENTIFIER: the launch-agent plist from the checked-in template; only the label, the
# bundle identifier and the agent-access Mach service name (<identifier>.mcp, AA 3.4) are rendered, and the result
# must keep the template's ProgramArguments (1.4.1) and its MachServices dictionary with the name rendered.
render_agent_plist() {
    local file="$1" identifier="$2"
    cp "$TEMPLATE" "$file" || fail "cannot copy $TEMPLATE"
    plutil -replace Label -string "$identifier.agent" "$file" \
        && plutil -replace AssociatedBundleIdentifiers -json "[\"$identifier\"]" "$file" \
        && plutil -replace MachServices -json "{\"$identifier.mcp\":true}" "$file" \
        || fail "cannot render $file"
    plutil -lint -s "$file" || fail "$file does not lint"
    check_agent_plist "$file"
}

# check_agent_plist FILE: the rendered plist keeps the literal ProgramArguments array of the template and its
# EnvironmentVariables (the agent's space-efficient allocator mode, PN 1.15), and holds no placeholder.
check_agent_plist() {
    local file="$1" expected actual key
    for key in ProgramArguments EnvironmentVariables; do
        expected="$(plutil -extract "$key" json -o - "$TEMPLATE")" || fail "the template has no $key"
        actual="$(plutil -extract "$key" json -o - "$file")" || fail "$file has no $key"
        [[ "$actual" == "$expected" ]] || fail "$file $key $actual differ from the template's $expected"
    done
    local label service
    label="$(plutil -extract Label raw -o - "$file")" || fail "$file has no Label"
    service="${label%.agent}.mcp"
    expected="$(plutil -extract MachServices json -o - "$TEMPLATE" | sed "s/@AGENT_ACCESS_SERVICE@/$service/")" \
        || fail "the template has no MachServices"
    actual="$(plutil -extract MachServices json -o - "$file")" || fail "$file has no MachServices"
    [[ "$actual" == "$expected" ]] || fail "$file MachServices $actual differ from the template's rendered $expected"
    if grep -q '@[A-Z_]*@' "$file"; then
        fail "$file still holds a template placeholder"
    fi
}

# app_entitlements_json: the entitlements an identity-signed app carries, as sorted compact JSON: exactly those of
# Packaging/Fabric.entitlements, and for a debuggable gui-suite bundle (--debuggable) those plus
# com.apple.security.get-task-allow, the one entitlement that lets heap and sample read the hardened agent's writable
# memory for BB-A28's bundle variant (CR-W12-88). Signing and verification both read it, so they never disagree.
app_entitlements_json() {
    local json
    json="$(plutil -convert json -o - "$ENTITLEMENTS")" || return 1
    if [[ $DEBUGGABLE -eq 1 ]]; then
        printf '%s' "$json" | jq -S -c '. + {"com.apple.security.get-task-allow": true}'
    else
        printf '%s' "$json" | jq -S -c .
    fi
}

# sign_bundle APP IDENTIFIER: inside out, the frameworks, the agent-access helper (its own identifier
# <identifier>.mcp, the hardened runtime and no entitlements, AA 3.2) and then the app, no timestamp. Signed with the
# identity, the app carries the hardened runtime and exactly the entitlements of Packaging/Fabric.entitlements (backbone
# 1.4, CR-W12-58, CR-W12-88): microphone, camera and location, which a hardened process is refused without, and no
# disable-library-validation, which probe AA-P5 showed the re-signed WebRTC framework does not need. A debuggable
# gui-suite bundle's app adds get-task-allow (app_entitlements_json), written to a file that lives only for the app's
# `codesign` call. An ad-hoc unit-test bundle's app is not hardened: library validation refuses an ad-hoc framework in
# an ad-hoc hardened process (neither has a Team ID), so its WebRTC would not load.
sign_bundle() {
    local app="$1" identifier="$2" signer framework granted="" signed=0
    local hardening=(--options runtime --entitlements "$ENTITLEMENTS")
    signer="$SIGNING_SHA1"
    if [[ "$SIGN_MODE" == adhoc ]]; then
        signer=-
        hardening=()
    fi
    for framework in "$app"/Contents/Frameworks/*.framework; do
        [[ -d "$framework" ]] || continue
        codesign --force --sign "$signer" --timestamp=none "$framework" >/dev/null 2>&1 \
            || fail "codesign failed on $framework"
    done
    if [[ -f "$app/Contents/Helpers/fabric-mcp" ]]; then
        codesign --force --sign "$signer" --identifier "$identifier.mcp" --options runtime --timestamp=none \
            "$app/Contents/Helpers/fabric-mcp" >/dev/null 2>&1 || fail "codesign failed on the fabric-mcp helper"
    fi
    if [[ "$SIGN_MODE" != adhoc && $DEBUGGABLE -eq 1 ]]; then
        granted="$(mktemp "${TMPDIR:-/tmp}/fabric-debuggable.XXXXXX")" || fail "cannot create the debuggable entitlements file"
        app_entitlements_json | plutil -convert xml1 -o "$granted" - \
            || { rm -f "$granted"; fail "cannot write the debuggable entitlements"; }
        hardening=(--options runtime --entitlements "$granted")
    fi
    codesign --force --sign "$signer" --identifier "$identifier" ${hardening[@]+"${hardening[@]}"} --timestamp=none "$app" \
        >/dev/null 2>&1 && signed=1
    [[ -n "$granted" ]] && rm -f "$granted"
    [[ $signed -eq 1 ]] || fail "codesign failed on $app"
}

# verify_bundle APP: the post-signing checks of PN 1.2.2 and ES 1.12 step 8; fails naming the first violation.
verify_bundle() {
    local app="$1" identifier requirement agent nested
    [[ -f "$app/Contents/Info.plist" ]] || fail "$app has no Contents/Info.plist"
    identifier="$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" \
        || fail "$app has no CFBundleIdentifier"
    codesign --verify --deep --strict "$app" >/dev/null 2>&1 || fail "codesign --verify --deep --strict rejects $app"
    requirement="$(codesign -dr - "$app" 2>/dev/null)" || fail "codesign -dr - failed on $app"
    check_requirement "$app" "$requirement" "$identifier"
    check_app_hardening "$app"
    app_check_suite_claims "$app" || fail "$app is a test copy that claims links or files"
    verify_helper "$app" "$identifier"
    nested="$(find "$app/Contents" -mindepth 1 \( -name '*.app' -o -name LoginItems \) -print -quit)"
    [[ -z "$nested" ]] || fail "$app holds a nested bundle at $nested; there is exactly one bundle (PN 1.2.1)"
    for agent in "$app"/Contents/Library/LaunchAgents/*.plist; do
        [[ -f "$agent" ]] || continue
        check_agent_plist "$agent"
    done
    return 0
}

# check_requirement CODE REQUIREMENT IDENTIFIER: the designated requirement of signed code names IDENTIFIER under the
# Apple Development leaf with the developer intermediate marker and holds no cdhash (it would change with every build);
# an ad-hoc requirement (`cdhash H"..."`, which names no identifier) is accepted only for a unit-test bundle.
check_requirement() {
    local code="$1" requirement="$2" identifier="$3"
    if [[ $ACCEPT_ADHOC -eq 1 && "$requirement" == *"cdhash"* ]]; then
        echo "bundle.sh: $code is ad-hoc signed, accepted for a unit-test bundle" >&2
        return 0
    fi
    [[ -n "$SIGNING_NAME" ]] || resolve_identity
    [[ "$requirement" != *"cdhash"* ]] \
        || fail "the designated requirement of $code contains a cdhash, so it would change with every build: $requirement"
    [[ "$requirement" == *"identifier \"$identifier\""* ]] \
        || fail "the designated requirement of $code does not name identifier \"$identifier\": $requirement"
    [[ "$requirement" == *"anchor apple generic"* ]] \
        || fail "the designated requirement of $code lacks anchor apple generic (ad-hoc or self-signed): $requirement"
    [[ "$requirement" == *"certificate leaf[subject.CN] = \"$SIGNING_NAME\""* ]] \
        || fail "the designated requirement of $code does not name the leaf \"$SIGNING_NAME\": $requirement"
    [[ "$requirement" == *"$DEVELOPER_MARKER"* ]] \
        || fail "the designated requirement of $code lacks the developer intermediate marker: $requirement"
}

# check_app_hardening APP: the app signed with the identity carries the hardened runtime (the `runtime` flag) and
# exactly the entitlements app_entitlements_json names, compared as sorted JSON, so neither a missing one nor an added
# one (disable-library-validation, allow-dyld-environment-variables, and get-task-allow unless --debuggable) passes;
# the app of an ad-hoc unit-test bundle carries no hardened runtime, which would keep its ad-hoc WebRTC framework from
# loading (CR-W12-88).
check_app_hardening() {
    local app="$1" details expected actual named="$ENTITLEMENTS"
    [[ $DEBUGGABLE -eq 1 ]] && named="$ENTITLEMENTS plus get-task-allow"
    details="$(codesign -dv "$app" 2>&1)" || fail "codesign -dv failed on $app"
    if [[ $ACCEPT_ADHOC -eq 1 && "$details" == *"Signature=adhoc"* ]]; then
        [[ ! "$details" =~ flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\) ]] \
            || fail "$app is ad-hoc signed with the hardened runtime, which refuses its ad-hoc WebRTC framework"
        return 0
    fi
    [[ "$details" =~ flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\) ]] || fail "$app lacks the hardened runtime"
    expected="$(app_entitlements_json)" || fail "cannot read $ENTITLEMENTS"
    actual="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)" || fail "codesign cannot read the entitlements of $app"
    [[ -n "$actual" ]] || fail "$app carries no entitlements; it needs those of $named"
    actual="$(printf '%s' "$actual" | plutil -convert json -o - - | jq -S -c .)" || fail "cannot read the entitlements of $app"
    [[ "$actual" == "$expected" ]] || fail "the entitlements of $app $actual differ from those of $named $expected"
}

# verify_helper APP IDENTIFIER: the agent-access helper, when the bundle has one, is signed as <identifier>.mcp with
# the hardened runtime (the `runtime` flag among the signature's flags, beside `adhoc` in a unit-test bundle) and a
# designated requirement checked as the app's is (AA 3.2).
verify_helper() {
    local app="$1" identifier="$2" helper="$1/Contents/Helpers/fabric-mcp" details requirement
    [[ -f "$helper" ]] || return 0
    details="$(codesign -dv "$helper" 2>&1)" || fail "codesign -dv failed on $helper"
    [[ "$details" == *"Identifier=$identifier.mcp"* ]] || fail "$helper is not signed as $identifier.mcp"
    [[ "$details" =~ flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\) ]] || fail "$helper lacks the hardened runtime"
    requirement="$(codesign -dr - "$helper" 2>/dev/null)" || fail "codesign -dr - failed on $helper"
    check_requirement "$helper" "$requirement" "$identifier.mcp"
}

case "$COMMAND" in
    agent-plist)
        [[ -n "$OUTPUT_FILE" ]] || usage "agent-plist needs --output FILE"
        identifier="$(app_identity_value BundleIdentifier)" || exit 1
        render_agent_plist "$OUTPUT_FILE" "$identifier"
        exit 0 ;;
    sign)
        [[ -d "$TARGET_APP" ]] || fail "no bundle at $TARGET_APP"
        identifier="$(plutil -extract CFBundleIdentifier raw -o - "$TARGET_APP/Contents/Info.plist")" \
            || fail "$TARGET_APP has no CFBundleIdentifier"
        sign_bundle "$TARGET_APP" "$identifier"
        verify_bundle "$TARGET_APP"
        exit 0 ;;
    verify)
        [[ -d "$TARGET_APP" ]] || fail "no bundle at $TARGET_APP"
        verify_bundle "$TARGET_APP"
        exit 0 ;;
esac

# 2. Build (ES 1.12 steps 1 and 2). A real bundle is compiled with BuildIdentity's channel set to its own (`build_channel`),
# so its logging subsystem, signal names, Keychain prefix and data root are the channel's; a suite bundle is compiled
# as the tests channel. The channel reaches the compiler through the environment of the build commands alone
# (`build_environment`), so a build that is stopped leaves no file changed.
STAGING=""
# Runs on every exit: removes a half-built or refused bundle.
clean_up() {
    [[ -n "$STAGING" ]] && rm -rf "$STAGING"
    return 0
}
trap clean_up EXIT

"$SCRIPT_DIR/fetch-webrtc.sh" >/dev/null || fail "WebRTC is not available"

BUILD_CHANNEL="$(build_channel)"
check_checked_in_identity "$BUILD_IDENTITY"
BUILD_ENV=()
while IFS= read -r variable; do BUILD_ENV+=("$variable"); done < <(build_environment "$SUITE" "$BUILD_CHANNEL")
[[ ${#BUILD_ENV[@]} -eq 2 ]] || fail "cannot name the build channel"

SWIFT_FLAGS=(-c "$CONFIGURATION" --cache-path "$SWIFTPM_CACHE")
[[ -n "$SCRATCH_PATH" ]] && SWIFT_FLAGS+=(--scratch-path "$SCRATCH_PATH")
PRODUCT=Fabric
[[ "$SUITE" == platform ]] && PRODUCT=FabricPlatformProbe
if [[ $SKIP_BUILD -eq 0 ]]; then
    # The production catalog's index follows the tool files before the app is built (agent access 5.8), so the bundle
    # serves exactly the tools whose files it holds; lint L38 compares the checked-in index.
    /bin/bash "$SCRIPT_DIR/generate-catalog-index.sh" || fail "scripts/generate-catalog-index.sh failed"
    (cd "$REPO_ROOT" && env "${BUILD_ENV[@]}" swift build "${SWIFT_FLAGS[@]}" --product "$PRODUCT" >&2) || fail "swift build --product $PRODUCT failed"
    (cd "$REPO_ROOT" && env "${BUILD_ENV[@]}" swift build "${SWIFT_FLAGS[@]}" --product FabricMCPBridge >&2) || fail "swift build --product FabricMCPBridge failed"
fi
BIN_PATH="$(cd "$REPO_ROOT" && env "${BUILD_ENV[@]}" swift build "${SWIFT_FLAGS[@]}" --show-bin-path)" || fail "cannot locate the build products"
check_compiled_channel "$BIN_PATH/$PRODUCT" "$BUILD_CHANNEL"

# 3. Layout (backbone 1.4; PN 1.2.1; ES 1.12 steps 3 to 6), assembled beside the target and moved into place.
IDENTIFIER="$(app_identity_value BundleIdentifier)" || exit 1
BUNDLE_NAME="$(app_identity_value BundleName)" || exit 1
mkdir -p "$OUTPUT" || fail "cannot create $OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd -P)"
STAGING="$(mktemp -d "$OUTPUT/.staging.XXXXXX")" || fail "cannot create a staging folder in $OUTPUT"
APP="$STAGING/$BUNDLE_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Sounds" "$APP/Contents/Library/LaunchAgents" \
    || fail "cannot create the bundle folders"
cp "$BIN_PATH/$PRODUCT" "$APP/Contents/MacOS/Fabric" || fail "cannot copy the $PRODUCT executable"
cp "$BIN_PATH/FabricMCPBridge" "$APP/Contents/Helpers/fabric-mcp" || fail "cannot copy the fabric-mcp helper"
app_render_info_plist "$APP" || fail "rendering Info.plist failed"
if [[ -n "$SUITE" ]]; then
    # A test copy must never become a handler of `matrix:` links, sign-in callbacks or files on the owner's Mac.
    app_strip_suite_claims "$APP" || fail "cannot remove the link and file claims of a test copy"
fi
if [[ "$SUITE" == gui ]]; then
    # A gui test copy is never brought forward by its own launch (`app_mark_suite_accessory`).
    app_mark_suite_accessory "$APP" || fail "cannot mark the test copy as an accessory application at launch"
fi
BUILD_ID="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"
[[ "$BUILD_ID" =~ ^[0-9a-f]{32}$ ]] || fail "cannot generate a build ID"
plutil -replace FabricBuildID -string "$BUILD_ID" "$APP/Contents/Info.plist" || fail "cannot write FabricBuildID"
if [[ -n "$SUITE" ]]; then
    plutil -replace FabricTestSuite -string "$SUITE" "$APP/Contents/Info.plist" || fail "cannot write FabricTestSuite"
    # The channel the suite bundle was compiled as (always tests, `build_channel`), so a runner can refuse a copy an
    # older checkout assembled as a real channel; a real bundle carries no such key.
    plutil -replace FabricBuildChannel -string "$BUILD_CHANNEL" "$APP/Contents/Info.plist" || fail "cannot write FabricBuildChannel"
fi
app_icon "$APP" || fail "the icon step failed"
app_localisation "$APP" || fail "the localisation step failed"
cp "$REPO_ROOT/Packaging/Sounds/fabric-ring.caf" "$APP/Contents/Resources/Sounds/" || fail "cannot copy the ring sound"
# Lato with its licence (DESIGN.md principle 19), where FabricTextLayout's `Typeface` finds it in the assembled app.
ditto "$REPO_ROOT/Sources/FabricTextLayout/Resources/Fonts" "$APP/Contents/Resources/Fonts" || fail "cannot copy the Lato faces"
render_agent_plist "$APP/Contents/Library/LaunchAgents/$IDENTIFIER.agent.plist" "$IDENTIFIER"
# Every bundle carries WebRTC, the platform suite's too: its probe links FabricUI for the glass probe shell, and FabricUI
# links WebRTC through FabricCallMedia (CR-W14-56).
app_copy_webrtc "$APP" || fail "copying WebRTC failed"
app_check_linkage "$APP" || fail "the linkage check failed"
app_check_production_plist "$APP" || fail "the production Info.plist check failed"

# Keep the SwiftPM products, their matching dSYMs and all profiling builds intact.
# Only the two staged executables in an optimized release go through this step.
if [[ "$BUILD_CHANNEL" == release && "$CONFIGURATION" == release ]]; then
    /usr/bin/python3 -I -B "$SCRIPT_DIR/preview/trim.py" "$APP" || fail "preparing release executables failed"
    check_compiled_channel "$APP/Contents/MacOS/Fabric" "$BUILD_CHANNEL"
fi

# 4. Sign inside out and verify (backbone 1.4; PN 1.2.2; ES 1.12 steps 7 and 8).
sign_bundle "$APP" "$IDENTIFIER"
verify_bundle "$APP"

FINAL="$OUTPUT/$BUNDLE_NAME.app"
rm -rf "$FINAL" && mv "$APP" "$FINAL" || fail "cannot move the bundle to $FINAL"

if [[ $AUDIT -eq 1 ]]; then
    AUDIT_APP="$STAGING/FabricAudit.app"
    SUBSYSTEM="$IDENTIFIER"
    app_audit_bundle "$FINAL" "$AUDIT_APP" "$SUBSYSTEM" || fail "assembling the audit bundle failed"
    mkdir -p "$AUDIT_APP/Contents/Library/LaunchAgents" || fail "cannot create the audit LaunchAgents folder"
    render_agent_plist "$AUDIT_APP/Contents/Library/LaunchAgents/$IDENTIFIER.audit.agent.plist" "$IDENTIFIER.audit"
    sign_bundle "$AUDIT_APP" "$IDENTIFIER.audit"
    verify_bundle "$AUDIT_APP"
    rm -rf "$OUTPUT/FabricAudit.app" && mv "$AUDIT_APP" "$OUTPUT/FabricAudit.app" \
        || fail "cannot move the audit bundle into $OUTPUT"
    echo "$OUTPUT/FabricAudit.app"
fi
echo "$FINAL"
