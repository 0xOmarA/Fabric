#!/usr/bin/env bash
# The optional UI-automation layer (ES 1.10.1, BB 1.5; PLAN W12.1): an XCUITest bundle that drives the already
# assembled Fabric.app out of process through its accessibility tree. `scripts/test.sh gui-automation` and
# `scripts/test.sh gui-notify` dispatch here; neither runs under `swift test` and neither gates a package.
#
# Usage:
#   scripts/gui-automation.sh [gui-automation] [--app APP] [--build-only] [--dry-run]
#       ES-S7: assembles the gui suite bundle (scripts/bundle.sh --suite gui) unless --app names one, generates the
#       UI-test project under .tools/xcui/run-<timestamp>/ from Tests/XCUI, and runs FabricAppUITests on a scratch data
#       root under that run folder (the main window, Export Logs and Settings with performAccessibilityAudit()).
#   scripts/gui-automation.sh gui-notify --banner TEXT [--app APP] [--dry-run]
#       PN 4.2: the XCUITest repeat of PN-M1 and PN-M2 on the production bundle (scripts/bundle.sh without --suite,
#       or --app): NotificationClickUITests clicks a real banner of the bundle whose text is --banner (required) and
#       checks that the UI comes to the front with one regular instance.
#
#   --app APP      use an assembled bundle instead of assembling one
#   --build-only   generate the project and run `xcodebuild build-for-testing` only (no app is launched)
#   --dry-run      print what would run and change nothing
#
# Needs Xcode (`xcode-select -p` inside Xcode.app) and, once, the Accessibility permission of the UI-test runner,
# which macOS asks the owner for at the first run; the project is generated, never checked in (*.xcodeproj is
# ignored by git). Generated files and the scratch data root stay under .tools/xcui/ in the repository.
#
# While the run asks for the built-in display (FABRIC_WINDOW_SCREEN=builtin, compared without regard to case; the
# machine queue sets it), neither mode tests: the script prints a skip line and exits 0 before it assembles a bundle
# or starts `xcodebuild test`. Starting the tests launches the UI-test runner app before any test's setUp can skip,
# and that launch may ask for the runner's Accessibility permission or turn on Automation Mode, prompts on the main
# display; the tests then launch Fabric, activating it, and click and type. --build-only still builds (it launches
# nothing). The owner runs these at the Mac, outside the queue (docs/TESTING.md section 2 "UI").
# Exit status: 0 passed (or built, or skipped under the request), 1 a test failed, 64 bad arguments, 69 a required
# tool is missing.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SOURCES="$REPO_ROOT/Tests/XCUI"

usage() { echo "gui-automation.sh: $*" >&2; exit 64; }
missing() { echo "gui-automation.sh: $*" >&2; exit 69; }

MODE=gui-automation
case "${1:-}" in
    gui-automation | gui-notify) MODE="$1"; shift ;;
esac
APP=""
BANNER=""
BUILD_ONLY=0
DRY_RUN=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) [[ $# -ge 2 ]] || usage "--app needs a bundle"; APP="$2"; shift 2 ;;
        --banner) [[ $# -ge 2 ]] || usage "--banner needs a text"; BANNER="$2"; shift 2 ;;
        --build-only) BUILD_ONLY=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        *) usage "unknown argument $1" ;;
    esac
done

# The owner's rule of 2026-11-09: no run that asks for the built-in display starts the UI-test runner (see above).
if [[ $BUILD_ONLY -eq 0 && "$(printf '%s' "${FABRIC_WINDOW_SCREEN:-}" | tr '[:upper:]' '[:lower:]')" == builtin ]]; then
    echo "gui-automation.sh: skipped $MODE: FABRIC_WINDOW_SCREEN=builtin asks for the built-in display, and starting the UI-test runner may show prompts on the main display and its tests take the person's focus and input; run it at the Mac outside the queue"
    exit 0
fi

# run CMD...: runs the command, or prints it under --dry-run.
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'would run:'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

case "$(xcode-select -p 2>/dev/null)" in
    *.app/Contents/Developer) ;;
    *) missing "Xcode is not the selected developer directory (xcode-select -p); the UI-test layer needs Xcode" ;;
esac
command -v xcodebuild >/dev/null 2>&1 || missing "xcodebuild is missing"
[[ -f "$SOURCES/project.pbxproj.template" ]] || missing "Tests/XCUI/project.pbxproj.template is missing"

RUN="$REPO_ROOT/.tools/xcui/run-$(date +%Y%m%d-%H%M%S)"
PROJECT="$RUN/FabricXCUI.xcodeproj"
DERIVED="$RUN/DerivedData"
ROOT="$RUN/data-root"

# 1. The bundle under test.
if [[ -z "$APP" ]]; then
    case "$MODE" in
        gui-automation) BUNDLE_ARGS=(--suite gui --output "$RUN/bundle") ;;
        gui-notify) BUNDLE_ARGS=(--channel development --output "$RUN/bundle") ;;
    esac
    if [[ $BUILD_ONLY -eq 0 ]]; then
        if [[ $DRY_RUN -eq 1 ]]; then
            run "$SCRIPT_DIR/bundle.sh" "${BUNDLE_ARGS[@]}"
            APP="$RUN/bundle/Fabric.app"
        else
            APP="$("$SCRIPT_DIR/bundle.sh" "${BUNDLE_ARGS[@]}" | tail -n 1)" || { echo "gui-automation.sh: bundle.sh failed" >&2; exit 1; }
        fi
    fi
fi
if [[ $BUILD_ONLY -eq 0 && $DRY_RUN -eq 0 ]]; then
    [[ -d "$APP/Contents/MacOS" ]] || usage "$APP is not an assembled bundle"
    APP="$(cd "$APP" && pwd -P)"
fi

# 2. The generated project: the checked-in template with the sources folder filled in; xcodebuild creates the
# target's scheme (FabricXCUITests) itself.
if [[ $DRY_RUN -eq 1 ]]; then
    echo "would generate $PROJECT from $SOURCES"
else
    mkdir -p "$PROJECT" "$ROOT" || { echo "gui-automation.sh: cannot create $RUN" >&2; exit 1; }
    sed "s|@XCUI_SOURCES@|$SOURCES|" "$SOURCES/project.pbxproj.template" > "$PROJECT/project.pbxproj"
fi

XCODEBUILD=(xcodebuild -project "$PROJECT" -scheme FabricXCUITests -destination "platform=macOS" -derivedDataPath "$DERIVED" -resultBundlePath "$RUN/result.xcresult")
if [[ $BUILD_ONLY -eq 1 ]]; then
    run "${XCODEBUILD[@]}" build-for-testing
    exit $?
fi

# 3. The tests, with the bundle and the scratch root passed to the runner (TEST_RUNNER_ prefixed variables reach
# the test process without the prefix), and in both modes the run's settings Fabric's LaunchForwarding passes on
# (FABRIC_SIGNPOSTS, FABRIC_WINDOW_SCREEN, each when set), which the test passes on to the app: LaunchServices starts it
# outside the runner's environment, so without them a quiet run's app would signpost and open its windows on the main
# display. A run that asks for the built-in display never gets here (above); both classes also skip every test while it is
# builtin, for a run started from Xcode. What macOS starts on its own in gui-notify (the UI role a banner click starts, the
# agent SMAppService registered and the UI role that agent launches) gets no environment of the run: see docs/TESTING.md
# section 2 "UI".
case "$MODE" in
    gui-automation)
        run env TEST_RUNNER_FABRIC_XCUI_APP="$APP" TEST_RUNNER_FABRIC_XCUI_ROOT="$ROOT" \
            ${FABRIC_SIGNPOSTS:+TEST_RUNNER_FABRIC_SIGNPOSTS="$FABRIC_SIGNPOSTS"} \
            ${FABRIC_WINDOW_SCREEN:+TEST_RUNNER_FABRIC_WINDOW_SCREEN="$FABRIC_WINDOW_SCREEN"} \
            "${XCODEBUILD[@]}" test -only-testing:FabricXCUITests/FabricAppUITests
        status=$? ;;
    gui-notify)
        identifier="$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist" 2>/dev/null)"
        if [[ $DRY_RUN -eq 0 && -z "$identifier" ]]; then
            usage "$APP has no CFBundleIdentifier"
        fi
        [[ -n "$BANNER" ]] || usage "gui-notify needs --banner: the text of a message the installed Fabric will notify"
        run env TEST_RUNNER_FABRIC_XCUI_BANNER="$BANNER" TEST_RUNNER_FABRIC_XCUI_BUNDLE_ID="$identifier" \
            ${FABRIC_WINDOW_SCREEN:+TEST_RUNNER_FABRIC_WINDOW_SCREEN="$FABRIC_WINDOW_SCREEN"} \
            "${XCODEBUILD[@]}" test -only-testing:FabricXCUITests/NotificationClickUITests
        status=$? ;;
esac
[[ $status -eq 0 ]] && exit 0
exit 1
