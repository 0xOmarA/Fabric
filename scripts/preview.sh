#!/usr/bin/env bash
# Assembles the owner's own build of Fabric (a real channel's identity, release configuration, no test suite) from a commit of develop, then checks it on disk. It never launches the bundle: a bundle assembled
# without --suite is the real app, and only the owner starts it.
#
# Usage:
#   scripts/preview.sh build [--ref REF] [--channel C] [--priority P] [--dest DIR] [--replace] [--proof]
#                                       build REF (default develop) as channel C and check it
#   scripts/preview.sh check APP SOURCE [--channel C]
#                                       check an assembled bundle against the checkout it came from
#
# C is development (default: app.fabric.mac.dev, "Fabric Dev") or release (app.fabric.mac, "Fabric").
#
# --dest puts the build in DIR (relative to the main repository; default build/preview), so a second build goes beside
# the first (--dest build/preview-2). A build never replaces a Fabric.app already at its destination unless --replace is
# given, and it refuses before anything is built, so an earlier build the owner has is never overwritten by accident.
#
# build checks out REF, detached, in a checkout of its own (.build/preview-source in the main repository, kept between
# runs), assembles there through the machine limiter (priority P, default 9) and puts the bundle at
# build/preview/Fabric.app of the main repository with BUILD-INFO.txt beside it. Each channel has a build folder of its
# own in that checkout (release .build/b, development .build/b-development): the channel is compiled into the lowest
# module, so one folder for both would recompile nearly everything at every switch. The builds of both channels take
# turns (one limiter group for the checkout). bundle.sh passes the channel to the compiler through its build's
# environment and rewrites no file.
# With --proof the bundle goes to build/preview/NOT-FOR-USE-pipeline-proof/ (NOT-FOR-USE-release-channel/ for the
# release channel) instead, its executable loses its execute bit after the checks and LaunchServices forgets it: it
# proves the pipeline and warms the channel's build folder, and nobody runs it.
#
# Exit status: 0 built and every check passed, 1 a step or a check failed, 64 bad arguments.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MAIN="$(cd "$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)/.." && pwd -P)"
SOURCE="$MAIN/.build/preview-source"
DESTINATION="$MAIN/build/preview"
QUEUE="$MAIN/.tools/testq/q"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

fail() { echo "preview.sh: $*" >&2; exit 1; }
usage() { echo "preview.sh: $*" >&2; exit 64; }
q() { /usr/bin/python3 "$QUEUE" "$@"; }

check_bundle() {
    /usr/bin/python3 "$SCRIPT_DIR/preview/check.py" "$@"
}

COMMAND="${1:-}"
[[ -n "$COMMAND" ]] || usage "name a command: build or check"
shift
case "$COMMAND" in
    check)
        [[ $# -eq 2 || $# -eq 4 ]] || usage "check needs APP and SOURCE, and optionally --channel C"
        check_bundle "$@"
        exit $? ;;
    build) ;;
    *) usage "unknown command $COMMAND" ;;
esac

REF=develop
REPLACE=0
CHANNEL=development
PRIORITY=9
PROOF=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) [[ $# -ge 2 ]] || usage "--ref needs a value"; REF="$2"; shift 2 ;;
        --channel) [[ $# -ge 2 ]] || usage "--channel needs a value"; CHANNEL="$2"; shift 2 ;;
        --priority) [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || usage "--priority needs a number"; PRIORITY="$2"; shift 2 ;;
        --dest) [[ $# -ge 2 ]] || usage "--dest needs a folder"; DESTINATION="$2"; shift 2 ;;
        --replace) REPLACE=1; shift ;;
        --proof) PROOF=1; shift ;;
        *) usage "unknown argument $1" ;;
    esac
done

case "$CHANNEL" in
    release) SCRATCH="$SOURCE/.build/b" ;;
    development) SCRATCH="$SOURCE/.build/b-development" ;;
    *) usage "unknown channel $CHANNEL" ;;
esac
COMMIT="$(git -C "$MAIN" rev-parse --verify "$REF^{commit}")" || fail "$REF names no commit"
[[ "$DESTINATION" == /* ]] || DESTINATION="$MAIN/$DESTINATION"

# Where the bundle goes, known before anything is built: a proof build's own folder inside the destination, or the
# destination itself, which must not already hold a build unless --replace says so.
if [[ $PROOF -eq 1 ]]; then
    if [[ "$CHANNEL" == release ]]; then
        PLACE="$DESTINATION/NOT-FOR-USE-release-channel"
    else
        PLACE="$DESTINATION/NOT-FOR-USE-pipeline-proof"
    fi
else
    PLACE="$DESTINATION"
    if [[ -e "$PLACE/Fabric.app" && $REPLACE -eq 0 ]]; then
        fail "$PLACE already holds a Fabric.app; refusing to replace it (choose another --dest, or pass --replace)"
    fi
fi

# 1. The checkout the build is made from: the commit alone, whatever the folder held before (a build an older bundle.sh
# made, killed before it restored BuildIdentity.swift, left that file changed).
if [[ ! -e "$SOURCE/.git" ]]; then
    git -C "$MAIN" worktree add --detach "$SOURCE" "$COMMIT" >/dev/null || fail "cannot create the checkout $SOURCE"
fi
git -C "$SOURCE" checkout --detach --force --quiet "$COMMIT" || fail "cannot check out $COMMIT in $SOURCE"
git -C "$SOURCE" clean -fdq || fail "cannot clean $SOURCE"
[[ -z "$(git -C "$SOURCE" status --porcelain)" ]] || fail "$SOURCE still differs from $COMMIT"
[[ -e "$SOURCE/.tools" ]] || ln -s "$MAIN/.tools" "$SOURCE/.tools" || fail "cannot link .tools into $SOURCE"
echo "building $COMMIT ($(git -C "$SOURCE" log -1 --format='%cd %s' --date=format:'%Y-%m-%d %H:%M'))"

# 2. Assemble through the machine limiter into a staging folder beside the destination.
mkdir -p "$DESTINATION" || fail "cannot create $DESTINATION"
touch "$DESTINATION/.metadata_never_index"
STAGING="$(mktemp -d "$DESTINATION/.staging.XXXXXX")" || fail "cannot create a staging folder"
trap 'rm -rf "$STAGING"' EXIT
JOB="$(q submit --class build --priority "$PRIORITY" --label "preview-build-$CHANNEL" --cwd "$SOURCE" --group "$SOURCE" -- \
    "$SOURCE/scripts/bundle.sh" assemble --channel "$CHANNEL" --configuration release \
    --scratch-path "$SCRATCH" --output "$STAGING" | tail -n 1 | awk '{print $1}')"
[[ -n "$JOB" ]] || fail "the machine limiter took no job"
echo "build job $JOB (log: q log $JOB)"
while true; do
    q wait --max 540 "$JOB" >/dev/null
    [[ $? -eq 3 ]] || break
done
STATUS="$(q status "$JOB")"
if [[ "$STATUS" != *"exit=0"* ]]; then
    q log "$JOB" --tail 40 >&2
    fail "the build failed: $STATUS"
fi
[[ -d "$STAGING/Fabric.app" ]] || fail "the build left no Fabric.app in $STAGING"
[[ -z "$(git -C "$SOURCE" status --porcelain)" ]] || fail "the build left $SOURCE changed: $(git -C "$SOURCE" status --porcelain)"

# 3. Into place, then the checks; a proof build is disarmed after them.
mkdir -p "$PLACE" || fail "cannot create $PLACE"
rm -rf "$PLACE/Fabric.app" "$PLACE/BUILD-INFO.txt"
mv "$STAGING/Fabric.app" "$PLACE/Fabric.app" || fail "cannot move the bundle to $PLACE"
APP="$PLACE/Fabric.app"
{
    if [[ $PROOF -eq 1 ]]; then
        echo "NOT FOR USE: a proof of the build pipeline. Its executable cannot run. Do not open it."
    else
        echo "Fabric preview ($CHANNEL channel) for the owner, built $(date '+%Y-%m-%d %H:%M %Z')."
    fi
    echo "commit:  $COMMIT"
    echo "subject: $(git -C "$SOURCE" log -1 --format=%s)"
    echo "bundle:  $(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")" \
        "$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")" \
        "($(plutil -extract CFBundleVersion raw -o - "$APP/Contents/Info.plist"))," \
        "build ID $(plutil -extract FabricBuildID raw -o - "$APP/Contents/Info.plist")"
} > "$PLACE/BUILD-INFO.txt"

check_bundle "$APP" "$SOURCE" --channel "$CHANNEL"
CHECKED=$?
if [[ $PROOF -eq 1 ]]; then
    chmod a-x "$APP/Contents/MacOS/Fabric" "$APP/Contents/Helpers/fabric-mcp"
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1
fi
[[ $CHECKED -eq 0 ]] || fail "a check failed; the bundle at $APP is not ready"
cat "$PLACE/BUILD-INFO.txt"
echo "$APP"
