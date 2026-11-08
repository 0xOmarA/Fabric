#!/usr/bin/env bash
# Parity oracle of the lint engine (BB 1.7; run-17 package L-ENGINE). The lint rules moved from a bash script that
# started about 134,000 grep, awk and sed processes per run to scripts/lint/engine.pl, which reads every file once.
# The move is only sound if the engine prints exactly what the old script printed, so this script runs the old
# script (taken from a git revision, or from a file) and the engine on the same inputs and compares their standard output, standard
# error and exit status byte for byte. It runs by hand when the engine's text rules change, never inside a test run.
#
# Usage: scripts/lint/parity.sh capture-old (--ref REV | --old-script FILE) --out DIR [--corpora KINDS]
#                                                       corpora and the old outputs
#        scripts/lint/parity.sh run-new --out DIR [--corpora KINDS]      this checkout's engine on them
#        scripts/lint/parity.sh compare --out DIR [--corpora KINDS]      exit 0 when every pair is identical
# capture-old takes the old script either as scripts/lint.sh at the git revision REV (the real use) or as FILE (the
# parity tests' stand-in, which needs no repository); exactly one of the two is required.
# KINDS is a comma-separated choice of real, mutated, synthetic and fx (default all four); `--corpora fx` checks
# the fixtures alone in seconds, where the tree corpora take the old script most of an hour.
#
# Corpora, each made once by the first capture-old that selects it, from this checkout:
#   real      Sources, Tests, Package.swift and the lists of scripts/, as they are
#   mutated   the same with every allowlist, task-roots.txt and large-tables.txt emptied and every `// Act` line of
#             Tests removed; both scripts also run with their island files and target exemptions blanked, so L2,
#             L4, L5, L8, L9, L12, L14, L16 and the design-token rule fire hundreds of times across real code
#   synthetic seeded token soup in the folders the rules look at, for state-machine combinations no real file has
#   fx-*      every fixture root of Tests/FabricToolingTests/Fixtures/lint of a rule the old script had (L2 to L16 but L6,
#             L29), each run with its own rule
# L1 and L6 are not in the fx corpus: their fixtures hold checked-in SwiftPM output (`package.json`, `symbolgraphs/`)
# and no manifest since CR-W13-77, which the old script cannot read, and LintFixtureTests judge them; L6 is not in the
# tree corpora either (the old script built the package for it). The old script's
# design-token rule L17 is the engine's L29 (docs/TESTING.md section 3): every run of that rule, on a tree or on the
# fixtures of Fixtures/lint/L29, passes L17 to the old script and L29 to the engine and is recorded under one name,
# and the old output is compared with the rule id renamed. The old script takes an id it does not know for a rule
# with nothing to report and prints clean, so compare also refuses a reference in which a bad-* fixture found
# nothing: such a run compared nothing. The engine's stderr line `lint: read N files once, started K tools` is not
# part of the old output and is left out of the comparison.
#
# Every lint run goes through the machine queue as the caller's job: run this script itself as a queue job of class
# lint.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
REPO="$(cd "$SCRIPT_DIR/../.." && pwd -P)" || exit 70
MODE="${1:-}"
shift || true
REF=""
OLD_SCRIPT=""
OUT=""
CORPORA="real,mutated,synthetic,fx"
while [[ $# -gt 0 ]]; do
    [[ $# -ge 2 ]] || { echo "parity: $1 needs a value" >&2; exit 64; }
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --old-script) OLD_SCRIPT="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --corpora) CORPORA="$2"; shift 2 ;;
        *) echo "parity: unknown argument $1" >&2; exit 64 ;;
    esac
done
[[ -n "$OUT" ]] || { echo "parity: --out is required" >&2; exit 64; }
[[ -n "$CORPORA" ]] || { echo "parity: --corpora names no kind" >&2; exit 64; }
for kind in ${CORPORA//,/ }; do
    case "$kind" in
        real | mutated | synthetic | fx) ;;
        *) echo "parity: unknown corpus kind $kind (real, mutated, synthetic, fx)" >&2; exit 64 ;;
    esac
done
mkdir -p "$OUT" || exit 70
OUT="$(cd "$OUT" && pwd -P)" || exit 70
export FABRIC_SWIFTPM_CACHE="$REPO/.tools/swiftpm-cache"
unset FABRIC_SCRATCH_PATH

TREE_RULES="L1 L2 L3 L4 L5 L7 L8 L9 L10 L11 L12 L13 L14 L15 L16 L17"
# The fixture folders of rules the old script had (L29 is its L17); new rules' fixtures are not part of the fx corpus.
OLD_FIXTURE_RULES="L2 L3 L4 L5 L7 L8 L9 L10 L11 L12 L13 L14 L15 L16 L29"

die() { echo "parity: $*" >&2; exit 70; }

# wants KIND: whether --corpora selects the corpus kind KIND.
wants() { case ",$CORPORA," in *",$1,"*) return 0 ;; *) return 1 ;; esac }

# kind_of NAME: the kind (real, mutated, synthetic or fx) of the corpus folder NAME.
kind_of() { case "$1" in fx-*) echo fx ;; *) echo "$1" ;; esac }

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

# make_corpora: makes every selected corpus that is missing. Each is built in $OUT/corpora.partial and moved into
# $OUT/corpora when complete, so an interrupted capture never leaves half a corpus to compare.
make_corpora() {
    local corpora="$OUT/corpora" partial="$OUT/corpora.partial" list rule name folder
    rm -rf "$partial"
    mkdir -p "$corpora" "$partial" || die "cannot create $corpora"
    if wants real && [[ ! -d "$corpora/real" ]]; then
        copy_tree "$partial/real"
        mv "$partial/real" "$corpora/real" || die "cannot finish the real corpus"
    fi
    if wants mutated && [[ ! -d "$corpora/mutated" ]]; then
        copy_tree "$partial/mutated"
        for list in "$partial/mutated"/scripts/*allowlist*.txt "$partial/mutated/scripts/task-roots.txt" "$partial/mutated/scripts/large-tables.txt"; do
            : > "$list" || die "cannot empty $list"
        done
        find "$partial/mutated/Tests" -name '*.swift' -not -path '*/Fixtures/*' -exec perl -ni -e 'print unless m{^\s*// Act\s*$}' {} + \
            || die "cannot remove the // Act lines"
        mv "$partial/mutated" "$corpora/mutated" || die "cannot finish the mutated corpus"
    fi
    if wants synthetic && [[ ! -d "$corpora/synthetic" ]]; then
        make_synthetic "$partial/synthetic"
        mv "$partial/synthetic" "$corpora/synthetic" || die "cannot finish the synthetic corpus"
    fi
    if wants fx; then
        for folder in "$REPO"/Tests/FabricToolingTests/Fixtures/lint/*/*/; do
            [[ -d "$folder" ]] || die "no fixture roots under Tests/FabricToolingTests/Fixtures/lint"
            folder="${folder%/}"
            name="${folder##*/}"
            rule="${folder%/*}"
            rule="${rule##*/}"
            # Rules the engine gained after the move (L18 to L28) have no counterpart in the old script.
            [[ " $OLD_FIXTURE_RULES " == *" $rule "* ]] || continue
            [[ -d "$corpora/fx-$rule-$name" ]] && continue
            rsync -a "$folder/" "$partial/fx-$rule-$name/" || die "cannot copy $folder"
            mv "$partial/fx-$rule-$name" "$corpora/fx-$rule-$name" || die "cannot finish fx-$rule-$name"
        done
    fi
    rmdir "$partial" || die "cannot remove $partial"
}

# rule_on_side SIDE RULE: the id under which SIDE's script knows RULE. The design-token rule is L17 in the old
# script and L29 in the engine, whichever id the corpus's rule list or fixture folder names it by.
rule_on_side() {
    case "$1:$2" in
        old:L29) echo L17 ;;
        new:L17) echo L29 ;;
        *) echo "$2" ;;
    esac
}

# run_side SIDE LINT MUTATED-LINT: runs LINT (MUTATED-LINT on the mutated tree) on every selected corpus, one run
# per rule, into $OUT/SIDE/<corpus>/<rule>.{out,err,status}.
run_side() {
    local side="$1" lint="$2" mutated_lint="$3" corpus name rule rules run_rule script status
    for corpus in "$OUT"/corpora/*/; do
        corpus="${corpus%/}"
        name="${corpus##*/}"
        wants "$(kind_of "$name")" || continue
        mkdir -p "$OUT/$side/$name" || die "cannot create $OUT/$side/$name"
        case "$name" in
            real | synthetic) rules="$TREE_RULES"; script="$lint" ;;
            mutated) rules="$TREE_RULES"; script="$mutated_lint" ;;
            fx-*) rule="${name#fx-}"; rules="${rule%%-*}"; script="$lint" ;;
        esac
        for rule in $rules; do
            run_rule="$(rule_on_side "$side" "$rule")"
            # A run that finished is kept, so an interrupted capture resumes where it stopped.
            [[ -f "$OUT/$side/$name/$rule.status" ]] && continue
            # Both scripts are bash scripts. They run through bash, not by their own path: macOS assesses a newly
            # written executable on its first exec, which costs up to seconds per copied script.
            bash "$script" --root "$corpus" --rules "$run_rule" > "$OUT/$side/$name/$rule.out" 2> "$OUT/$side/$name/$rule.err"
            status=$?
            echo "$status" > "$OUT/$side/$name/$rule.status"
            echo "parity: $side $name $rule -> $status" >&2
        done
    done
}

case "$MODE" in
    capture-old)
        if [[ -n "$REF" && -n "$OLD_SCRIPT" ]] || [[ -z "$REF" && -z "$OLD_SCRIPT" ]]; then
            echo "parity: capture-old needs exactly one of --ref and --old-script" >&2; exit 64
        fi
        [[ -z "$OLD_SCRIPT" || -f "$OLD_SCRIPT" ]] || { echo "parity: no old script at $OLD_SCRIPT" >&2; exit 64; }
        make_corpora
        rm -rf "$OUT/old-script" "$OUT/old-mutated-script"
        mkdir -p "$OUT/old-script/scripts" "$OUT/old-mutated-script/scripts" || die "cannot create the old script folders"
        if [[ -n "$REF" ]]; then
            git -C "$REPO" show "$REF:scripts/lint.sh" > "$OUT/old-script/scripts/lint.sh" || die "no scripts/lint.sh at $REF"
        else
            cp "$OLD_SCRIPT" "$OUT/old-script/scripts/lint.sh" || die "cannot copy $OLD_SCRIPT"
        fi
        cp "$OUT/old-script/scripts/lint.sh" "$OUT/old-mutated-script/scripts/lint.sh" || die "cannot copy the old script"
        chmod +x "$OUT/old-script/scripts/lint.sh" "$OUT/old-mutated-script/scripts/lint.sh"
        mutated="$OUT/old-mutated-script/scripts/lint.sh"
        # The blanked copy runs only on the mutated tree, so its markers are needed only when that tree is selected.
        if wants mutated; then
            substitute "$mutated" 's/^ISLAND_FILES="\n.*?\n"$/ISLAND_FILES=""/ms'
            substitute "$mutated" 's/" FabricPresentation FabricUI$/"/mg'
            substitute "$mutated" 's/" FabricNet FabricTestHarness$/"/mg'
            substitute "$mutated" "s/GREP_SKIP_NAME='LogExport\\*\\.swift'/GREP_SKIP_NAME='\\\\0'/"
            substitute "$mutated" 's{\*/MediaLocator\.swift\) ;;}{*/MediaLocator.swift.never) ;;}'
            substitute "$mutated" 's{Sources/FabricUI/Design/\*\) continue ;;}{Sources/FabricUI/Design/never/*) continue ;;}'
        fi
        run_side old "$OUT/old-script/scripts/lint.sh" "$mutated"
        ;;
    run-new)
        [[ -d "$OUT/corpora" ]] || die "run capture-old first"
        rm -rf "$OUT/new-script" "$OUT/new-mutated-script"
        for corpus in "$OUT"/corpora/*/; do
            name="${corpus%/}"
            name="${name##*/}"
            wants "$(kind_of "$name")" && { rm -rf "$OUT/new/$name" || die "cannot clear $OUT/new/$name"; }
        done
        for folder in new-script new-mutated-script; do
            mkdir -p "$OUT/$folder/scripts" || die "cannot create $OUT/$folder"
            cp "$REPO/scripts/lint.sh" "$OUT/$folder/scripts/lint.sh" || die "cannot copy lint.sh"
            rsync -a --exclude parity.sh "$REPO/scripts/lint" "$OUT/$folder/scripts/" || die "cannot copy scripts/lint"
        done
        rules="$OUT/new-mutated-script/scripts/lint/rules"
        if wants mutated; then
            substitute "$rules/L2.pm" 's/^our \@ISLAND_FILES = \(.*?\);$/our \@ISLAND_FILES = ();/ms'
            substitute "$rules/L4.pm" 's/^our \@DATE_EXEMPT = \(.*?\);$/our \@DATE_EXEMPT = ();/m'
            substitute "$rules/L4.pm" 's/^our \@LOCALE_EXEMPT = \(.*?\);$/our \@LOCALE_EXEMPT = ();/m'
            substitute "$rules/L4.pm" 's/^our \@URLSESSION_EXEMPT = \(.*?\);$/our \@URLSESSION_EXEMPT = ();/m'
            substitute "$rules/L4.pm" 's/^our \$DATE_SKIP_NAME = .*;$/our \$DATE_SKIP_NAME = undef;/m'
            substitute "$rules/L14.pm" 's/^our \$MEDIA_LOCATOR = .*;$/our \$MEDIA_LOCATOR = "MediaLocator.swift.never";/m'
            substitute "$rules/L29.pm" 's{^our \$DESIGN_FOLDER = .*;$}{our \$DESIGN_FOLDER = "Sources/FabricUI/Design/never/";}m'
        fi
        run_side new "$OUT/new-script/scripts/lint.sh" "$OUT/new-mutated-script/scripts/lint.sh"
        ;;
    compare)
        shopt -s nullglob
        differ=0
        compared=0
        findings=0
        for old in "$OUT"/old/*/*.status; do
            stem="${old%.status}"
            rel="${stem#$OUT/old/}"
            wants "$(kind_of "${rel%%/*}")" || continue
            new="$OUT/new/$rel"
            compared=$((compared + 1))
            findings=$((findings + $(wc -l < "$stem.out")))
            if [[ "$rel" =~ ^fx-L[0-9]+-bad && "$(cat "$stem.status")" == 0 ]]; then
                echo "VOID reference $rel: the old script found nothing in a bad fixture, so it did not run the rule"
                differ=$((differ + 1)); continue
            fi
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
        echo "parity: $compared runs compared, $differ differ, $findings finding lines in the references"
        [[ $differ -eq 0 && $compared -gt 0 ]] || exit 1
        ;;
    *) echo "parity: unknown mode $MODE" >&2; exit 64 ;;
esac
