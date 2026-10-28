#!/usr/bin/env bash
# Parity oracle of the lint engine (BB 1.7; run-17 package L-ENGINE). The lint rules moved from a bash script that
# started about 134,000 grep, awk and sed processes per run to scripts/lint/engine.pl, which reads every file once.
# The move is only sound if the engine prints exactly what the old script printed, so this script runs the old
# script (taken from a git revision) and the engine on the same inputs and compares their standard output, standard
# error and exit status byte for byte. It runs by hand when the engine's text rules change, never inside a test run.
#
# Usage: scripts/lint/parity.sh capture-old --ref REV --out DIR   corpora and the old script's outputs
#        scripts/lint/parity.sh run-new --out DIR                  this checkout's engine on the same corpora
#        scripts/lint/parity.sh compare --out DIR                  exit 0 when every pair is identical
#
# Corpora, made once by capture-old from this checkout:
#   real      Sources, Tests, Package.swift and the lists of scripts/, as they are
#   mutated   the same with every allowlist, task-roots.txt and large-tables.txt emptied and every `// Act` line of
#             Tests removed; both scripts also run with their island files and target exemptions blanked, so L2,
#             L4, L5, L8, L9, L12, L14, L16 and the design-token rule fire hundreds of times across real code
#   synthetic seeded token soup in the folders the rules look at, for state-machine combinations no real file has
#   fx-*      every fixture root of Tests/FabricToolingTests/Fixtures/lint, each run with its own rule
# L6 runs only on its fixtures (on a whole tree it builds the package; L-TOOLS replaces it). The old script's
# design-token rule L17 is the engine's L29 (docs/TESTING.md section 3), so the old output is compared with
# the rule id renamed. The engine's stderr line `lint: read N files once, started K tools` is not part of the old
# output and is left out of the comparison.
#
# Every lint run goes through the machine queue as the caller's job: run this script itself as a queue job of class
# lint.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
REPO="$(cd "$SCRIPT_DIR/../.." && pwd -P)" || exit 70
MODE="${1:-}"
shift || true
REF=""
OUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        *) echo "parity: unknown argument $1" >&2; exit 64 ;;
    esac
done
[[ -n "$OUT" ]] || { echo "parity: --out is required" >&2; exit 64; }
mkdir -p "$OUT" || exit 70
OUT="$(cd "$OUT" && pwd -P)" || exit 70
export FABRIC_SWIFTPM_CACHE="$REPO/.tools/swiftpm-cache"
unset FABRIC_SCRATCH_PATH

TREE_RULES="L1 L2 L3 L4 L5 L7 L8 L9 L10 L11 L12 L13 L14 L15 L16 L17"

die() { echo "parity: $*" >&2; exit 70; }

# substitute FILE PERL-EXPRESSION: applies a perl substitution to FILE and fails when it changed nothing.
substitute() {
    local before after
    before="$(shasum "$1")" || die "cannot read $1"
    perl -0pi -e "$2" "$1" || die "substitution failed in $1"
    after="$(shasum "$1")" || die "cannot read $1"
    [[ "${before%% *}" != "${after%% *}" ]] || die "substitution $2 changed nothing in $1"
}

# copy_tree DEST: the inputs of the lint rules of this checkout.
copy_tree() {
    mkdir -p "$1/scripts" || die "cannot create $1"
    rsync -a --exclude '__pycache__' "$REPO/Sources" "$REPO/Tests" "$REPO/Package.swift" "$1/" || die "cannot copy the tree"
    rsync -a "$REPO/scripts/templates" "$1/scripts/" || die "cannot copy the templates"
    cp "$REPO"/scripts/*.txt "$1/scripts/" || die "cannot copy the lists"
    ln -s "$REPO/.tools" "$1/.tools" || die "cannot link .tools"
}

# make_synthetic DEST: a corpus of token soup (seeded, so it is the same every time) in the folders the rules look
# at: quotes, raw and multi-line strings, interpolations, comments of both kinds, escapes and every rule's
# patterns, mixed so the state machines of the views meet combinations no real file has.
make_synthetic() {
    mkdir -p "$1/scripts" || die "cannot create $1"
    cp "$REPO/Package.swift" "$1/" || die "cannot copy Package.swift"
    ln -s "$REPO/.tools" "$1/.tools" || die "cannot link .tools"
    perl -e '
        my $root = $ARGV[0];
        my @tokens = map { chomp; $_ } <STDIN>;
        push @tokens, (" ") x 6;
        srand(17);
        my @folders = qw(Sources/FabricCore/Repositories Sources/FabricCore Sources/FabricUI/Views Sources/FabricUI/Design
            Sources/FabricAppRole Sources/FabricTestHarness Sources/FabricPresentation Sources/FabricNet/Credentials
            Tests/FabricRuntimeTests Tests/FabricWorkTests Tests/FabricCoreTests Tests/Peers/nio);
        for my $index (0 .. 239) {
            my $folder = $folders[$index % @folders];
            system("mkdir", "-p", "$root/$folder") == 0 or die;
            my $python = $folder =~ m{Peers} && $index % 2;
            my $name = $python ? "peer$index.py" : "File$index.swift";
            open(my $fh, ">", "$root/$folder/$name") or die;
            print $fh "import SwiftUI\n" if $folder =~ m{FabricUI} && $index % 3;
            for my $line (1 .. 60 + int(rand(60))) {
                my $text = join("", map { $tokens[int(rand(@tokens))] } 1 .. int(rand(9)));
                $text = "    $text" if rand() < 0.4;
                $text = "# $text" if $python && rand() < 0.3;
                print $fh "$text\n";
            }
            close $fh;
        }' "$1" <<'TOKENS' || die "cannot generate the synthetic corpus"
"
"""
#"
"#
##"
"##
\(
\
\"
(
)
//
/*
*/
{
}
package func load(
-> Int?
-> Int??
 where T: P
-> [String: Int]?
 async
 throws
@Test func testShape() {
@Test(.tags) func shapeWorks() {
// Arrange
// Act
// Assert
// Note
print(
Swift.print(
Date()
Date.now
unsafe
unsafeFlags
Task {
Task.detached
Task<Int, Never> {
/tmp
/var/folders
/private/tmp/x
$TMPDIR
${TMPDIR}
mktemp
mktemp -d
mktemp -t x
getenv("TMPDIR")
["TMPDIR"]
temporaryDirectory
DARWIN_USER_TEMP_DIR
import Foundation
import Testing
@testable import FabricCore
import struct FabricNet.Thing
Button(
Image(
Toggle {
.accessibilityLabel(
Text(
reveal(
revealKey {
func revealKey(
withSecretBytes {
DestructiveConsent(
.init(confirming:
SealingKeyCreator(
ReadEvidence(
.init(seen:
NSColor.systemRed
.labelColor
Color.red
.foregroundStyle(.blue)
ofSize: 12
.system(size: 9)
systemImage: "x"
systemName:
sql: "
mayPark
automatic
Automatic
access_token=
_matrix/media
WebKit
WKWebView
static func decodeAll() async
func parseIt() async {
@concurrent
nonisolated(unsafe)
@unchecked Sendable
fatalError(
precondition(
DispatchQueue.main.sync
URLSession
Locale.current
String(format:
NSLog(
os_log(
x
let
=
:
,
.
#
~
`
;
|
>
2>
TOKENS
}

make_corpora() {
    local corpora="$OUT/corpora" list rule name folder
    if [[ -d "$corpora" ]]; then
        [[ -d "$corpora/synthetic" ]] || make_synthetic "$corpora/synthetic"
        return 0
    fi
    mkdir -p "$corpora.partial" || die "cannot create $corpora.partial"
    copy_tree "$corpora.partial/real"
    copy_tree "$corpora.partial/mutated"
    for list in "$corpora.partial/mutated"/scripts/*allowlist*.txt "$corpora.partial/mutated/scripts/task-roots.txt" "$corpora.partial/mutated/scripts/large-tables.txt"; do
        : > "$list" || die "cannot empty $list"
    done
    find "$corpora.partial/mutated/Tests" -name '*.swift' -not -path '*/Fixtures/*' -exec perl -ni -e 'print unless m{^\s*// Act\s*$}' {} + \
        || die "cannot remove the // Act lines"
    make_synthetic "$corpora.partial/synthetic"
    for folder in "$REPO"/Tests/FabricToolingTests/Fixtures/lint/*/*/; do
        folder="${folder%/}"
        name="${folder##*/}"
        rule="${folder%/*}"
        rule="${rule##*/}"
        rsync -a "$folder/" "$corpora.partial/fx-$rule-$name/" || die "cannot copy $folder"
    done
    mv "$corpora.partial" "$corpora" || die "cannot finish $corpora"
}

# run_side SIDE LINT: runs LINT on every corpus, one run per rule, into $OUT/SIDE/<corpus>/<rule>.{out,err,status}.
run_side() {
    local side="$1" lint="$2" mutated_lint="$3" corpus name rule script status
    for corpus in "$OUT"/corpora/*/; do
        corpus="${corpus%/}"
        name="${corpus##*/}"
        mkdir -p "$OUT/$side/$name" || die "cannot create $OUT/$side/$name"
        case "$name" in
            real | synthetic) rules="$TREE_RULES"; script="$lint" ;;
            mutated) rules="$TREE_RULES"; script="$mutated_lint" ;;
            fx-*) rule="${name#fx-}"; rules="${rule%%-*}"; script="$lint" ;;
        esac
        for rule in $rules; do
            [[ "$side" == new && "$rule" == L17 ]] && run_rule=L29 || run_rule="$rule"
            # A run that finished is kept, so an interrupted capture resumes where it stopped.
            [[ -f "$OUT/$side/$name/$rule.status" ]] && continue
            "$script" --root "$corpus" --rules "$run_rule" > "$OUT/$side/$name/$rule.out" 2> "$OUT/$side/$name/$rule.err"
            status=$?
            echo "$status" > "$OUT/$side/$name/$rule.status"
            echo "parity: $side $name $rule -> $status" >&2
        done
    done
}

case "$MODE" in
    capture-old)
        [[ -n "$REF" ]] || { echo "parity: capture-old needs --ref" >&2; exit 64; }
        make_corpora
        rm -rf "$OUT/old-script" "$OUT/old-mutated-script"
        mkdir -p "$OUT/old-script/scripts" "$OUT/old-mutated-script/scripts" || die "cannot create the old script folders"
        git -C "$REPO" show "$REF:scripts/lint.sh" > "$OUT/old-script/scripts/lint.sh" || die "no scripts/lint.sh at $REF"
        cp "$OUT/old-script/scripts/lint.sh" "$OUT/old-mutated-script/scripts/lint.sh" || die "cannot copy the old script"
        chmod +x "$OUT/old-script/scripts/lint.sh" "$OUT/old-mutated-script/scripts/lint.sh"
        mutated="$OUT/old-mutated-script/scripts/lint.sh"
        substitute "$mutated" 's/^ISLAND_FILES="\n.*?\n"$/ISLAND_FILES=""/ms'
        substitute "$mutated" 's/" FabricPresentation FabricUI$/"/mg'
        substitute "$mutated" 's/" FabricNet FabricTestHarness$/"/mg'
        substitute "$mutated" "s/GREP_SKIP_NAME='LogExport\\*\\.swift'/GREP_SKIP_NAME='\\\\0'/"
        substitute "$mutated" 's{\*/MediaLocator\.swift\) ;;}{*/MediaLocator.swift.never) ;;}'
        substitute "$mutated" 's{Sources/FabricUI/Design/\*\) continue ;;}{Sources/FabricUI/Design/never/*) continue ;;}'
        run_side old "$OUT/old-script/scripts/lint.sh" "$mutated"
        ;;
    run-new)
        [[ -d "$OUT/corpora" ]] || die "run capture-old first"
        rm -rf "$OUT/new-script" "$OUT/new-mutated-script" "$OUT/new"
        for folder in new-script new-mutated-script; do
            mkdir -p "$OUT/$folder/scripts" || die "cannot create $OUT/$folder"
            cp "$REPO/scripts/lint.sh" "$OUT/$folder/scripts/lint.sh" || die "cannot copy lint.sh"
            rsync -a --exclude parity.sh "$REPO/scripts/lint" "$OUT/$folder/scripts/" || die "cannot copy scripts/lint"
        done
        rules="$OUT/new-mutated-script/scripts/lint/rules"
        substitute "$rules/L2.pm" 's/^our \@ISLAND_FILES = \(.*?\);$/our \@ISLAND_FILES = ();/ms'
        substitute "$rules/L4.pm" 's/^our \@DATE_EXEMPT = \(.*?\);$/our \@DATE_EXEMPT = ();/m'
        substitute "$rules/L4.pm" 's/^our \@LOCALE_EXEMPT = \(.*?\);$/our \@LOCALE_EXEMPT = ();/m'
        substitute "$rules/L4.pm" 's/^our \@URLSESSION_EXEMPT = \(.*?\);$/our \@URLSESSION_EXEMPT = ();/m'
        substitute "$rules/L4.pm" 's/^our \$DATE_SKIP_NAME = .*;$/our \$DATE_SKIP_NAME = undef;/m'
        substitute "$rules/L14.pm" 's/^our \$MEDIA_LOCATOR = .*;$/our \$MEDIA_LOCATOR = "MediaLocator.swift.never";/m'
        substitute "$rules/L29.pm" 's{^our \$DESIGN_FOLDER = .*;$}{our \$DESIGN_FOLDER = "Sources/FabricUI/Design/never/";}m'
        run_side new "$OUT/new-script/scripts/lint.sh" "$OUT/new-mutated-script/scripts/lint.sh"
        ;;
    compare)
        differ=0
        compared=0
        for old in "$OUT"/old/*/*.status; do
            stem="${old%.status}"
            rel="${stem#$OUT/old/}"
            new="$OUT/new/$rel"
            compared=$((compared + 1))
            if ! cmp -s "$stem.status" "$new.status"; then
                echo "DIFF status $rel: $(cat "$stem.status") vs $(cat "$new.status" 2>/dev/null)"; differ=$((differ + 1)); continue
            fi
            if ! cmp -s <(sed -E 's/^L17 /L29 /' "$stem.out") "$new.out"; then
                echo "DIFF stdout $rel"; differ=$((differ + 1)); continue
            fi
            if ! cmp -s "$stem.err" <(grep -v '^lint: read [0-9]* files once, started [0-9]* tools$' "$new.err"); then
                echo "DIFF stderr $rel"; differ=$((differ + 1)); continue
            fi
        done
        findings=$(cat "$OUT"/old/*/*.out | wc -l)
        echo "parity: $compared runs compared, $differ differ, $findings finding lines in the references"
        [[ $differ -eq 0 && $compared -gt 0 ]] || exit 1
        ;;
    *) echo "parity: unknown mode $MODE" >&2; exit 64 ;;
esac
