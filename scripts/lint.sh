#!/usr/bin/env bash
# Fabric lint rules L1 to L17 (BB 1.7). Any finding fails the run.
#
# Usage: scripts/lint.sh [--root DIR] [--rules L1,L5,...]
#
#   --root DIR    repository root to check (default: the repository this script lives in); the tests of this
#                 script point it at one fixture per rule
#   --rules LIST  comma separated rule ids to run (default: all)
#
# Findings print as `L<n> <path>:<line>: <message>`. Allowlist files (scripts/*.txt in the checked root) list
# one repository-relative path per line; an entry ending in `/` allows a whole folder; `#` starts a comment.
#
# Environment: FABRIC_SWIFTPM_CACHE (SwiftPM cache folder), FABRIC_SCRATCH_PATH (SwiftPM build folder).
#
# Exit status: 0 clean, 1 findings, 64 bad arguments, 70 internal error. A tool that fails (grep, awk, sed, jq,
# swift, an unwritable scratch file) is an internal error and never reads as "nothing found".
#
# Written for bash 3.2 (the macOS system shell): no associative arrays, no mapfile. No process substitution
# and no `cmd | while` loops: every command's output goes to a file under $WORK and loops read that file, so
# the descriptor count stays flat however many Swift files exist.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)" || exit 70
RULES="L1,L2,L3,L4,L5,L6,L7,L8,L9,L10,L11,L12,L13,L14,L15,L16,L17"
SWIFTPM_CACHE="${FABRIC_SWIFTPM_CACHE:-$SCRIPT_DIR/../.tools/swiftpm-cache}"
# Build folder for the rules that run SwiftPM (L6 builds symbol graphs); FABRIC_SCRATCH_PATH keeps parallel
# checkouts and verifiers from colliding on `.build`. It belongs to this repository only: a --root elsewhere
# (a fixture, a copy) builds in its own `.build`, never in a folder another package or a running
# `swift test` holds the lock of.
SCRATCH_ARGS=()

OWN_ROOT="$ROOT"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) ROOT="$(cd "$2" 2>/dev/null && pwd -P)" || { echo "lint: --root $2 is not a folder" >&2; exit 64; }; shift 2 ;;
        --rules) RULES="$2"; shift 2 ;;
        *) echo "lint: unknown argument $1" >&2; exit 64 ;;
    esac
done

[[ -n "${FABRIC_SCRATCH_PATH:-}" && "$ROOT" == "$OWN_ROOT" ]] && SCRATCH_ARGS=(--scratch-path "$FABRIC_SCRATCH_PATH")

# Scratch files of the run stay in the repository this script belongs to, never in the per-user temporary folder
# (which nothing empties): $WORK is a folder run-XXXXXXXX of .build/lint-tmp, deleted when the run ends, and TMPDIR
# points into it for every tool the run starts, so the TemporaryDirectory.* folder and lock files that each
# `swift package` call makes go with it. A run killed with SIGKILL leaves its folder behind; the next run deletes
# it. Whether a folder is in use is decided by a lock, never by a pid: the run opens run.lock in its folder on
# descriptor 7 and flocks it, every tool it starts inherits that descriptor, and a folder goes only when its
# run.lock can be taken. Sweeping and creating happen under .build/lint-tmp/.runs.lock (descriptor 6, released
# once this run's folder is locked), so a sweep never sees a folder whose run.lock is not locked yet.
# Descriptors 8 and 9 are left alone: scripts/test.sh holds its own locks there and every lint run inherits them.
LINT_TMP_ROOT="$OWN_ROOT/.build/lint-tmp"
command -v perl >/dev/null 2>&1 || { echo "lint: internal error: required tool perl is missing from PATH (it takes the run folder's locks)" >&2; exit 70; }

# lint_lock_descriptor FD wait|now: an exclusive flock on the open file of descriptor FD, which this shell and
# every process it starts share; `wait` blocks until it is free, `now` fails at once when another file holds it.
lint_lock_descriptor() {
    perl -MFcntl=:flock -e '
        open(my $fh, ">>&=", $ARGV[0]) or exit 2;
        flock($fh, $ARGV[1] eq "wait" ? LOCK_EX : LOCK_EX | LOCK_NB) or exit 1;
        exit 0' "$1" "$2"
}

# lint_sweep_run_folders ROOT: deletes every run-* folder of ROOT whose run.lock can be taken; a folder without
# run.lock is half made by a run that was killed, and no run can be making one during the sweep.
lint_sweep_run_folders() {
    perl -MFcntl=:flock -e '
        my $root = $ARGV[0];
        opendir(my $listing, $root) or exit 0;
        my @runs = grep { /^run-/ && -d "$root/$_" } readdir($listing);
        closedir($listing);
        for my $run (@runs) {
            my $folder = "$root/$run";
            if (open(my $fh, "<", "$folder/run.lock")) {
                next unless flock($fh, LOCK_EX | LOCK_NB);
            }
            system("rm", "-rf", $folder) == 0 or print STDERR "lint: cannot delete the abandoned run folder $folder\n";
        }' "$1"
}

lint_scratch_failure() { echo "lint: internal error: $*" >&2; exit 70; }
mkdir -p "$LINT_TMP_ROOT" || lint_scratch_failure "cannot create $LINT_TMP_ROOT"
exec 6>>"$LINT_TMP_ROOT/.runs.lock" || lint_scratch_failure "cannot open $LINT_TMP_ROOT/.runs.lock"
lint_lock_descriptor 6 wait || lint_scratch_failure "cannot lock $LINT_TMP_ROOT/.runs.lock"
lint_sweep_run_folders "$LINT_TMP_ROOT"
WORK="$(mktemp -d "$LINT_TMP_ROOT/run-XXXXXXXX")" || lint_scratch_failure "cannot create a scratch folder in $LINT_TMP_ROOT"
trap 'rm -rf "$WORK"' EXIT
exec 7>"$WORK/run.lock" || lint_scratch_failure "cannot open $WORK/run.lock"
lint_lock_descriptor 7 now || lint_scratch_failure "cannot lock $WORK/run.lock"
exec 6>&-
mkdir "$WORK/tmp" || lint_scratch_failure "cannot create $WORK/tmp"
export TMPDIR="$WORK/tmp"
FINDINGS=0
ERRORS=0
# Shell glob of file names that grep_sources skips; set around one call by rules with a file-level exception.
GREP_SKIP_NAME='\0'
# Results of the helpers below that must not run in a subshell (a subshell would lose the error count).
LIST=""
CODE=""
NOSTR=""
SLURP=""

# The script itself holds at most about a dozen descriptors at once (loop redirections, one command's output
# and error files, the script file). A lower limit would make redirections fail in ways bash reports only as
# a message, so it is refused up front instead of being allowed to produce a hollow "clean".
MIN_DESCRIPTORS=24

# finding RULE PATH LINE MESSAGE: prints one finding and counts it.
finding() {
    FINDINGS=$((FINDINGS + 1))
    echo "$1 ${2#$ROOT/}:$3: $4"
}

# internal_error MESSAGE: records that the tooling failed, so the run can never end as clean.
internal_error() {
    ERRORS=$((ERRORS + 1))
    echo "lint: internal error: $*" >&2
}

wants() { case ",$RULES," in *",$1,"*) return 0 ;; *) return 1 ;; esac }

# capture_to OUT ERR OKMAX CMD...: runs CMD with standard output in OUT and standard error in ERR (or appended
# to OUT when ERR is `merge`). Exit statuses up to OKMAX are normal (grep exits 1 for "no match"); anything
# higher, or an OUT that was never created (the fork or the redirection failed), is an internal error.
capture_to() {
    local out="$1" err="$2" okmax="$3" status
    local errfile="$err"
    shift 3
    [[ "$err" == merge ]] && errfile="$WORK/stderr.merge"
    rm -f "$out" "$errfile"
    "$@" > "$out" 2> "$errfile"
    status=$?
    # Redirections are applied in order, so an existing ERR file proves both were opened.
    if [[ ! -f "$out" || ! -f "$errfile" || $status -gt $okmax ]]; then
        internal_error "$1 exited with status $status (limit $okmax)"
        [[ -f "$errfile" ]] && cat "$errfile" >&2
        return 1
    fi
    if [[ "$err" == merge ]]; then
        cat "$errfile" >> "$out" || { internal_error "cannot merge the output of $1"; return 1; }
    fi
    return 0
}

# capture OUT OKMAX CMD...: capture_to with standard error in a shared scratch file.
capture() {
    local out="$1" okmax="$2"
    shift 2
    capture_to "$out" "$WORK/stderr" "$okmax" "$@"
}

# grep_status ARGS...: `grep -q`; 0 found, 1 not found, 2 and the internal error counter for a grep failure.
grep_status() {
    local status
    grep -q "$@" 2>/dev/null
    status=$?
    if [[ $status -gt 1 ]]; then
        internal_error "grep -q $* exited with status $status"
        return 2
    fi
    return $status
}

# slurp FILE: the whole file in $SLURP, without a subshell.
slurp() {
    SLURP=""
    IFS= read -r -d '' SLURP < "$1"
    [[ -f "$1" ]] || internal_error "cannot read $1"
    return 0
}

# emit_lines FILE: prints every non-empty line of FILE as a finding (the awk based rules format their own).
emit_lines() {
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        FINDINGS=$((FINDINGS + 1))
        echo "$line"
    done < "$1"
}

# report_hits RULE FILE HITS MESSAGE: one finding per `line:text` hit of `grep -n` in HITS.
report_hits() {
    local hit
    while IFS= read -r hit; do
        [[ -z "$hit" ]] && continue
        finding "$1" "$2" "${hit%%:*}" "$4"
    done < "$3"
}

# grep_hits OUT REGEX FILE: the `grep -nE` hits of FILE in OUT; fails on tooling trouble.
grep_hits() { capture "$1" 1 grep -nE -- "$2" "$3"; }

# swift_list DIR: sets $LIST to a file listing the Swift files below DIR of the checked root, fixtures excluded.
swift_list() {
    local dir="$1" raw
    LIST="$WORK/lists/${dir//\//_}"
    [[ -f "$LIST" ]] && return 0
    raw="$LIST.raw"
    mkdir -p "$WORK/lists" || { internal_error "cannot create $WORK/lists"; return 1; }
    if [[ -d "$ROOT/$dir" ]]; then
        capture "$raw" 0 find "$ROOT/$dir" -name '*.swift' -not -path '*/Fixtures/*' \
            && capture "$LIST" 0 env LC_ALL=C sort "$raw"
    else
        : > "$LIST" || internal_error "cannot create $LIST"
    fi
}

# code_of FILE: sets $CODE to the file without comments, line numbers preserved, string literals kept.
code_of() {
    local out="$WORK/code/${1#$ROOT/}"
    CODE="$out"
    [[ -f "$out" ]] && return 0
    mkdir -p "${out%/*}" || { internal_error "cannot create ${out%/*}"; return 1; }
    capture "$out" 0 awk '
    {
        line = $0; out = ""; i = 1; n = length(line); instr = 0
        while (i <= n) {
            c = substr(line, i, 1); d = substr(line, i, 2)
            if (inblock) { if (d == "*/") { inblock = 0; i += 2 } else { i++ }; continue }
            if (instr) {
                out = out c
                if (c == "\\") { out = out substr(line, i + 1, 1); i += 2; continue }
                if (c == "\"") { instr = 0 }
                i++; continue
            }
            if (d == "/*") { inblock = 1; i += 2; continue }
            if (d == "//") { break }
            if (c == "\"") { instr = 1 }
            out = out c; i++
        }
        print out
    }' "$1"
}

# nostr_of FILE: sets $NOSTR to code_of with the contents of string literals blanked, so words inside strings
# never match.
nostr_of() {
    local out="$WORK/nostr/${1#$ROOT/}"
    code_of "$1" || return 1
    NOSTR="$out"
    [[ -f "$out" ]] && return 0
    mkdir -p "${out%/*}" || { internal_error "cannot create ${out%/*}"; return 1; }
    capture "$out" 0 sed -E 's/"([^"\\]|\\.)*"/""/g' "$CODE"
}

# in_allowlist FILE LISTFILE: whether the repository-relative path of FILE is listed.
in_allowlist() {
    local rel="${1#$ROOT/}" list="$ROOT/scripts/$2" entry
    [[ -f "$list" ]] || return 1
    while IFS= read -r entry; do
        entry="${entry%%#*}"
        entry="${entry#"${entry%%[![:space:]]*}"}"
        entry="${entry%"${entry##*[![:space:]]}"}"
        [[ -z "$entry" ]] && continue
        case "$entry" in
            */) [[ "$rel" == "$entry"* ]] && return 0 ;;
            *) [[ "$rel" == "$entry" ]] && return 0 ;;
        esac
    done < "$list"
    return 1
}

# grep_sources RULE REGEX MESSAGE [ALLOW...]: findings for REGEX in the code of every Sources file whose target
# is not named in ALLOW (exact target names).
grep_sources() {
    local rule="$1" regex="$2" message="$3"; shift 3
    local file target skip allowed
    swift_list Sources || return 0
    while IFS= read -r file; do
        case "${file##*/}" in $GREP_SKIP_NAME) continue ;; esac
        target="${file#$ROOT/Sources/}"
        target="${target%%/*}"
        skip=0
        for allowed in "$@"; do [[ "$target" == "$allowed" ]] && skip=1; done
        [[ $skip -eq 1 ]] && continue
        nostr_of "$file" || continue
        grep_hits "$WORK/hits.sources" "$regex" "$NOSTR" && report_hits "$rule" "$file" "$WORK/hits.sources" "$message"
    done < "$LIST"
}

# Frameworks BB 1.1 allows a target to import besides its direct dependencies. Foundation, os and Synchronization
# are allowed in every target but the dispatching executable: BB 1.1 is silent on them, yet under
# MemberImportVisibility a file that calls `Log.<category>.info` or uses `privacy:` must itself import os (Log
# returns an os.Logger), and a Mutex-backed source such as AttentionFacts' lives in Synchronization.
frameworks_of() {
    local common="Foundation os Synchronization"
    case "$1" in
        Fabric) echo "" ;;
        FabricSQLite) echo "$common SQLite3 Dispatch" ;;
        FabricCrypto) echo "$common CryptoKit CommonCrypto" ;;
        FabricStore) echo "$common CryptoKit" ;;
        FabricTestHarness) echo "$common Network" ;;
        FabricTestScratch) echo "$common System" ;;
        FabricTestScratchTesting) echo "$common Testing" ;;
        FabricNet) echo "$common Network CryptoKit" ;;
        FabricAccount) echo "$common Security" ;;
        FabricMedia) echo "$common ImageIO AVFoundation UniformTypeIdentifiers CoreGraphics CoreVideo CryptoKit" ;;
        FabricTextLayout) echo "$common CoreText CoreGraphics" ;;
        FabricCallMedia) echo "$common AVFoundation CoreMedia CoreVideo ScreenCaptureKit" ;;
        FabricPlatform) echo "$common AppKit CoreGraphics UserNotifications ServiceManagement OSLog Network" ;;
        FabricPresentation) echo "$common Observation" ;;
        FabricUI) echo "$common AppKit SwiftUI QuartzCore AVKit QuickLookUI AuthenticationServices CoreImage" ;;
        FabricAgentRole) echo "$common AppKit" ;;
        FabricAppRole) echo "$common AppKit" ;;
        FabricPlatformProbe) echo "$common AppKit UserNotifications ServiceManagement Security" ;;
        FabricTestDriver) echo "$common AppKit ApplicationServices CoreGraphics" ;;
        FabricMCP) echo "$common CryptoKit" ;;
        FabricMCPTesting) echo "$common CryptoKit" ;;
        FabricMCPBridge) echo "$common Security Dispatch" ;;
        FabricHost) echo "$common Network" ;;
        *) echo "$common" ;;
    esac
}


rule_L1() {
    [[ -d "$ROOT/Sources" ]] || return 0
    local dir target file frameworks deps allowed lineno module
    capture_to "$WORK/pkg.json" "$WORK/dump.err" 0 swift package --package-path "$ROOT" --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} dump-package || {
        slurp "$WORK/dump.err"
        finding L1 "$ROOT/Package.swift" 1 "swift package dump-package failed: ${SLURP:0:300}"
        return 0
    }
    for dir in "$ROOT"/Sources/*/; do
        dir="${dir%/}"
        target="${dir##*/}"
        capture "$WORK/deps" 0 jq -r --arg t "$target" '[.targets[] | select(.name == $t) | .dependencies[] | (.byName // .target // .product)[0]] | join(" ")' "$WORK/pkg.json" || continue
        read -r deps < "$WORK/deps"
        frameworks="$(frameworks_of "$target")" || { internal_error "frameworks_of $target failed"; continue; }
        allowed=" $deps $target $frameworks Swift _Concurrency "
        swift_list "Sources/$target" || continue
        while IFS= read -r file; do
            code_of "$file" || continue
            capture "$WORK/hits.imports" 1 grep -nE '^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+[A-Za-z]' "$CODE" || continue
            capture "$WORK/modules" 0 sed -E 's/^([0-9]+):[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((struct|class|enum|protocol|typealias|func|var|let)[[:space:]]+)?([A-Za-z0-9_]+).*/\1 \8/' "$WORK/hits.imports" || continue
            while read -r lineno module; do
                [[ -z "$module" ]] && continue
                case "$allowed" in
                    *" $module "*) ;;
                    *) finding L1 "$file" "$lineno" "$target imports $module, which is neither a direct dependency nor an allowed framework" ;;
                esac
                case "$target:$module" in
                    FabricTestHarness:Testing | FabricTestDoubles:Testing | FabricTestScratch:Testing | FabricTestTime:Testing | FabricTestStore:Testing | FabricTestServer:Testing)
                        finding L1 "$file" "$lineno" "test-support target $target imports Testing" ;;
                esac
            done < "$WORK/modules"
        done < "$LIST"
    done
}

# Files that hold `unsafe` (BB 1.6 lists only Sources files and no Tests file; an entry for a test file would
# belong here because test targets are compiled with `.strictMemorySafety()` too).
ISLAND_FILES="
Sources/FabricSQLite/
Sources/FabricStore/Isolation/StoreExecutors.swift
Sources/FabricCrypto/Primitives/CommonCryptoShim.swift
Sources/FabricCrypto/Primitives/SharedSecretBytes.swift
Sources/FabricAccount/Keychain/KeychainCalls.swift
Sources/FabricAccount/Platform/HostIdentity.swift
Sources/FabricAccount/CodeIdentity/ProcessCodeCalls.swift
Sources/FabricMCPRelay/Files/PosixRelayFiles.swift
Sources/FabricMCPBridge/OwnSignature.swift
Sources/FabricTextLayout/CoreTextBridge.swift
Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift
Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift
Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift
Sources/FabricHost/Environment/OwnFootprintIsland.swift
Sources/FabricAppRole/Launch/OwnFootprintIsland.swift
Sources/FabricTestHarness/Process/OwnFootprintIsland.swift
Tests/FabricDesignTests/Support/ViewTreeIsland.swift
"

rule_L2() {
    local folder file rel island ok
    for folder in Sources Tests; do
        swift_list "$folder" || continue
        while IFS= read -r file; do
            rel="${file#$ROOT/}"
            ok=0
            for island in $ISLAND_FILES; do
                case "$island" in */) [[ "$rel" == "$island"* ]] && ok=1 ;; *) [[ "$rel" == "$island" ]] && ok=1 ;; esac
            done
            [[ $ok -eq 1 ]] && continue
            nostr_of "$file" || continue
            grep_hits "$WORK/hits.unsafe" '(^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)' "$NOSTR" || continue
            capture "$WORK/hits.unsafe.kept" 1 grep -vE 'unsafeFlags' "$WORK/hits.unsafe" || continue
            report_hits L2 "$file" "$WORK/hits.unsafe.kept" "the unsafe keyword outside the island files of BB 1.6"
        done < "$LIST"
    done
}

rule_L3() {
    local file
    swift_list Sources || return 0
    while IFS= read -r file; do
        case "$file" in */Repositories/* | */Credentials/* | */Capabilities/* | */CryptoState/*) ;; *) continue ;; esac
        code_of "$file" || continue
        capture "$WORK/l3.out" 0 awk -v rule=L3 -v file="$file" -v root="$ROOT/" '
        function check(sig, startLine,    r, f) {
            if (sig !~ /->/) return
            r = sig; sub(/^.*->/, "", r); sub(/\{.*$/, "", r); sub(/[[:space:]]+where[[:space:]].*$/, "", r)
            gsub(/[[:space:]]+$/, "", r)
            if (r ~ /\?$/ && r !~ /\?\?$/) {
                f = file; sub(root, "", f)
                printf "%s %s:%d: package func returns an Optional, use a domain case (BB 5.5)\n", rule, f, startLine
            }
        }
        {
            if (!collecting && $0 ~ /(^|[[:space:]])package[[:space:]].*func[[:space:]]/) { collecting = 1; sig = ""; startLine = NR; depth = 0 }
            if (collecting) {
                sig = sig " " $0
                depth += gsub(/\(/, "(") - gsub(/\)/, ")")
                if (depth <= 0) { check(sig, startLine); collecting = 0 }
            }
        }' "$CODE" && emit_lines "$WORK/l3.out"
    done < "$LIST"
}

rule_L4() {
    grep_sources L4 '(^|[^A-Za-z0-9_.])((Swift|Foundation|os)\.)?(print|debugPrint|NSLog|os_log)\(' "forbidden logging call, use os.Logger through Log (BB 7)"
    GREP_SKIP_NAME='LogExport*.swift'
    grep_sources L4 '(^|[^A-Za-z0-9_])Date\(\)|(^|[^A-Za-z0-9_])Date\.now' "wall-clock Date outside FabricPresentation, FabricUI and log export (Law 14)" FabricPresentation FabricUI
    GREP_SKIP_NAME='\0'
    grep_sources L4 'localizedLowercase|lowercased\(with:|uppercased\(with:|capitalized\(with:|NumberFormatter|DateFormatter|Locale\.current|String\(format:' "locale-sensitive API outside FabricPresentation and FabricUI (Law 24)" FabricPresentation FabricUI
    grep_sources L4 'URLSession' "URLSession outside FabricNet and FabricTestHarness (Law 13)" FabricNet FabricTestHarness
}

rule_L5() {
    local file reveal=0 consent=0 sealing=0
    swift_list Sources || return 0
    while IFS= read -r file; do
        nostr_of "$file" || continue
        in_allowlist "$file" reveal-allowlist.txt && reveal=1 || reveal=0
        in_allowlist "$file" consent-allowlist.txt && consent=1 || consent=0
        in_allowlist "$file" sealing-creator-allowlist.txt && sealing=1 || sealing=0
        if [[ $reveal -eq 0 ]]; then
            grep_hits "$WORK/hits.reveal" '(^|[^A-Za-z0-9_])(reveal[A-Za-z]*|withSecretBytes)[[:space:]]*(\(|\{)' "$NOSTR" \
                && capture "$WORK/hits.reveal.kept" 1 grep -vE 'func[[:space:]]+(reveal[A-Za-z]*|withSecretBytes)' "$WORK/hits.reveal" \
                && report_hits L5 "$file" "$WORK/hits.reveal.kept" "reveal or withSecretBytes call outside scripts/reveal-allowlist.txt (BB 7.3)"
        fi
        if [[ $consent -eq 0 ]]; then
            grep_hits "$WORK/hits.consent" 'DestructiveConsent[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(|\.[[:space:]]*init[[:space:]]*\([[:space:]]*confirming:' "$NOSTR" \
                && report_hits L5 "$file" "$WORK/hits.consent" "DestructiveConsent constructed outside scripts/consent-allowlist.txt (BB 5.4)"
        fi
        if [[ $sealing -eq 0 ]]; then
            grep_hits "$WORK/hits.sealing" 'SealingKeyCreator[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(' "$NOSTR" \
                && report_hits L5 "$file" "$WORK/hits.sealing" "SealingKeyCreator constructed outside scripts/sealing-creator-allowlist.txt (EI 1.6)"
        fi
    done < "$LIST"
}

# jq program of rule L6: symbols of the module's own sources without a doc comment, as `file<TAB>line<TAB>path`.
L6_JQ='def key($path; $uri; $pos): ($path | join(".")) + "|" + $uri + "|" + ($pos.line | tostring) + ":" + ($pos.character | tostring);
.symbols as $all
| ($all | map(select(.location != null) | {key: key(.pathComponents; .location.uri; .location.position), value: true}) | from_entries) as $at
| $all[]
| select(.location != null and (.location.uri | startswith($prefix)) and .docComment == null)
| select((.kind.identifier == "swift.init" and ($at[key(.pathComponents[:-1]; .location.uri; .location.position)] // false)) | not)
| "\(.location.uri | ltrimstr("file://"))\t\(.location.position.line + 1)\t\(.pathComponents | join("."))"'

rule_L6() {
    [[ -d "$ROOT/Sources" ]] || return 0
    local written graph file line text
    capture_to "$WORK/symbols.out" merge 0 swift package --package-path "$ROOT" --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} dump-symbol-graph --minimum-access-level private --skip-synthesized-members || {
        capture "$WORK/symbols.tail" 0 tail -n 3 "$WORK/symbols.out" && slurp "$WORK/symbols.tail"
        finding L6 "$ROOT/Package.swift" 1 "swift package dump-symbol-graph failed: ${SLURP:0:400}"
        return 0
    }
    capture "$WORK/symbols.written" 0 sed -n 's/^Files written to //p' "$WORK/symbols.out" || return 0
    written=""
    while IFS= read -r line; do written="$line"; done < "$WORK/symbols.written"
    [[ -d "$written" ]] || { finding L6 "$ROOT/Package.swift" 1 "dump-symbol-graph wrote no symbol graph"; return 0; }
    for graph in "$written"/*.symbols.json; do
        [[ -f "$graph" ]] || continue
        capture "$WORK/symbols.hits" 0 jq -r --arg prefix "file://$ROOT/Sources/" "$L6_JQ" "$graph" || continue
        while IFS=$'\t' read -r file line text; do
            [[ -z "$file" ]] && continue
            finding L6 "$file" "$line" "$text has no doc comment"
        done < "$WORK/symbols.hits"
    done
}

rule_L7() {
    local file
    swift_list Sources || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        capture "$WORK/l7.out" 0 awk -v rule=L7 -v file="$file" -v root="$ROOT/" -v allow="$ROOT/scripts/concurrent-allowlist.txt" '
        BEGIN {
            while ((getline entry < allow) > 0) {
                sub(/#.*/, "", entry)
                split(entry, parts, /[ \t]+/)
                if (parts[1] != "" && parts[2] != "") listed[parts[1]] = 1
            }
        }
        { lines[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++) {
                if (lines[i] !~ /func[ \t]+[A-Za-z_]/) continue
                free = (lines[i] ~ /^(package |public |internal |private |fileprivate |nonisolated |@[A-Za-z]+ )*func /)
                stat = (lines[i] ~ /(^|[ \t])static[ \t]/)
                if (!free && !stat) continue
                sig = ""; for (j = i; j <= NR && j < i + 8; j++) { sig = sig " " lines[j]; if (lines[j] ~ /\{/) break }
                if (sig !~ /\)[^{]*[ \t]async([ \t{]|$)/) continue
                name = lines[i]; sub(/^.*func[ \t]+/, "", name); sub(/[^A-Za-z0-9_].*$/, "", name)
                lower = tolower(name)
                if (lower !~ /parse|decode|decrypt|layout|measure|index/) continue
                attr = (lines[i] ~ /@concurrent/) || (i > 1 && lines[i - 1] ~ /@concurrent/) || (i > 2 && lines[i - 2] ~ /@concurrent/)
                if (attr) continue
                f = file; sub(root, "", f)
                if ((f ":" name) in listed) continue
                printf "%s %s:%d: async function %s must be @concurrent or listed in scripts/concurrent-allowlist.txt with a reason\n", rule, f, i, name
            }
        }' "$CODE" && emit_lines "$WORK/l7.out"
    done < "$LIST"
}

rule_L8() {
    local file
    swift_list Sources || return 0
    while IFS= read -r file; do
        in_allowlist "$file" task-roots.txt && continue
        nostr_of "$file" || continue
        grep_hits "$WORK/hits.task" '(^|[^A-Za-z0-9_.])Task(<[^>{]*>)?(\([^)]*\))?[[:space:]]*\{|Task\.detached' "$NOSTR" \
            && report_hits L8 "$file" "$WORK/hits.task" "Task root outside scripts/task-roots.txt (BB 6.4)"
    done < "$LIST"
}

rule_L9() {
    local file
    swift_list Tests || return 0
    while IFS= read -r file; do
        capture "$WORK/l9.out" 0 awk -v rule=L9 -v file="$file" -v root="$ROOT/" '
        # The line without the contents of string literals, including multi-line ones whose state carries
        # over to the next line. A trailing `//` comment is kept verbatim.
        function stripped(s,    out, i, c, n) {
            out = ""; i = 1; n = length(s)
            while (i <= n) {
                c = substr(s, i, 1)
                if (inmulti) {
                    if (c == "\\") { i += 2 }
                    else if (substr(s, i, 3) == "\"\"\"") { inmulti = 0; i += 3 }
                    else { i++ }
                    continue
                }
                if (substr(s, i, 3) == "\"\"\"") { inmulti = 1; i += 3; continue }
                if (substr(s, i, 2) == "//") return out substr(s, i)
                if (c == "\"") {
                    i++
                    while (i <= n) {
                        c = substr(s, i, 1)
                        if (c == "\\") { i += 2; continue }
                        if (c == "\"") break
                        i++
                    }
                    i++
                    continue
                }
                out = out c; i++
            }
            return out
        }
        function fail(msg,    f) { f = file; sub(root, "", f); printf "%s %s:%d: %s\n", rule, f, testLine, msg }
        function finish(    expected, i) {
            if (ncomments != 3 || comments[1] != "// Arrange" || comments[2] != "// Act" || comments[3] != "// Assert") {
                fail(testName " must contain exactly the comments // Arrange, // Act, // Assert in that order")
            }
            state = 0
        }
        {
            code = stripped($0)
            if (state == 0) {
                if (code ~ /^[ \t]*@Test([ \t(]|$)/) { state = 1; testLine = NR }
                else next
            }
            if (state == 1) {
                if (code ~ /func[ \t]+[A-Za-z_]/) {
                    testName = code; sub(/^.*func[ \t]+/, "", testName); sub(/[^A-Za-z0-9_].*$/, "", testName)
                    if (testName ~ /^test/) fail("test name " testName " starts with test")
                    state = 2; depth = 0; opened = 0; ncomments = 0
                } else { next }
            }
            if (state == 2) {
                comment = ""
                if (match(code, /\/\//)) { comment = substr(code, RSTART); code = substr(code, 1, RSTART - 1) }
                if (opened && comment != "" ) {
                    sub(/[ \t]+$/, "", comment); ncomments++; comments[ncomments] = comment
                }
                n = gsub(/\{/, "{", code); m = gsub(/\}/, "}", code)
                if (n > 0) opened = 1
                depth += n - m
                if (opened && depth <= 0) finish()
            }
        }' "$file" && emit_lines "$WORK/l9.out"
    done < "$LIST"
}

rule_L10() {
    local config
    grep_sources L10 '@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)|DispatchQueue\.main\.sync|(^|[^A-Za-z0-9_])fatalError\(|(^|[^A-Za-z0-9_])precondition(Failure)?\(' "crash or isolation escape (BB 0.2)"
    [[ -d "$ROOT/Sources" ]] || return 0
    capture "$WORK/format.config" 0 swift format dump-configuration || return 0
    capture "$WORK/format.json" 0 jq -c '{version: 1, rules: (.rules | map_values(false) | .NeverForceUnwrap = true | .NeverUseForceTry = true | .NeverUseImplicitlyUnwrappedOptionals = true)}' "$WORK/format.config" || return 0
    slurp "$WORK/format.json"
    config="$SLURP"
    # swift-format exits 1 when it has diagnostics, which is the normal way to report findings.
    capture_to "$WORK/format.out" merge 1 swift format lint --strict --recursive --configuration "$config" "$ROOT/Sources" || return 0
    local hit
    # The pretty-printer rules (Indentation, LineLength, ...) cannot be switched off in a configuration; only
    # the three crash rules and parse failures count here.
    while IFS= read -r hit; do
        [[ -z "$hit" ]] && continue
        case "$hit" in
            *"[NeverForceUnwrap]"* | *"[NeverUseForceTry]"* | *"[NeverUseImplicitlyUnwrappedOptionals]"*) ;;
            *"["[A-Za-z]*"]"*) continue ;;
        esac
        FINDINGS=$((FINDINGS + 1))
        echo "L10 ${hit#$ROOT/}"
    done < "$WORK/format.out"
}

rule_L11() {
    local file has_sql=0 found=0 status
    swift_list Sources || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        grep_status -E '(^|[^A-Za-z0-9_])sql:[[:space:]]*"' "$CODE"
        [[ $? -eq 0 ]] && has_sql=1
    done < "$LIST"
    [[ $has_sql -eq 0 ]] && return 0
    swift_list Tests || return 0
    while IFS= read -r file; do
        case "$file" in */StatementPlanTests.swift) found=1 ;; esac
    done < "$LIST"
    [[ $found -eq 1 ]] || finding L11 "$ROOT/Tests" 1 "sql: literals exist but no StatementPlanTests.swift prepares them (DC 2.2)"
    [[ -s "$ROOT/scripts/large-tables.txt" ]]
    status=$?
    if [[ $status -eq 0 ]]; then
        grep_status -vE '^[[:space:]]*(#|$)' "$ROOT/scripts/large-tables.txt"
        status=$?
    fi
    [[ $status -eq 0 ]] || finding L11 "$ROOT/scripts/large-tables.txt" 1 "sql: literals exist but scripts/large-tables.txt lists no table"
}

rule_L12() {
    local file
    swift_list Sources || return 0
    while IFS= read -r file; do
        in_allowlist "$file" read-evidence-allowlist.txt && continue
        nostr_of "$file" || continue
        grep_hits "$WORK/hits.evidence" '(^|[^A-Za-z0-9_])ReadEvidence[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(|\.[[:space:]]*init[[:space:]]*\([[:space:]]*(seen|userAction):' "$NOSTR" \
            && report_hits L12 "$file" "$WORK/hits.evidence" "ReadEvidence initialiser outside scripts/read-evidence-allowlist.txt (PN 1.11.3)"
    done < "$LIST"
}

rule_L13() {
    local file declares=0 status
    swift_list Sources || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        grep_status -E '(^|[^A-Za-z0-9_])mayPark([^A-Za-z0-9_]|$)' "$CODE"
        [[ $? -eq 0 ]] && declares=1
    done < "$LIST"
    [[ $declares -eq 0 ]] && return 0
    swift_list Tests/FabricRuntimeTests || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        grep_status -E 'mayPark' "$CODE"
        status=$?
        [[ $status -eq 0 ]] && { grep_status -E 'automatic' "$CODE" && return 0; }
    done < "$LIST"
    swift_list Tests/FabricWorkTests || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        grep_status -E 'mayPark' "$CODE" || continue
        grep_status -E 'automatic|Automatic' "$CODE" && return 0
    done < "$LIST"
    finding L13 "$ROOT/Tests/FabricRuntimeTests" 1 "userParking .mayPark exists but FabricRuntimeTests has no registration check against LaneClass.automatic (BB 4.3)"
}

rule_L14() {
    local file
    swift_list Sources || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        case "$file" in
            */MediaLocator.swift) ;;
            *)
                grep_hits "$WORK/hits.media" '_matrix/media' "$CODE" \
                    && report_hits L14 "$file" "$WORK/hits.media" "_matrix/media outside MediaLocator.swift (ES1)" ;;
        esac
        grep_hits "$WORK/hits.token" 'access_token=' "$CODE" \
            && report_hits L14 "$file" "$WORK/hits.token" "access_token= in a URL (ES2)"
        grep_hits "$WORK/hits.webkit" '(^|[^A-Za-z0-9_])(WebKit|WKWebView)([^A-Za-z0-9_]|$)' "$CODE" \
            && report_hits L14 "$file" "$WORK/hits.webkit" "WebKit is not used (ES3)"
    done < "$LIST"
    swift_list Sources/FabricUI || return 0
    while IFS= read -r file; do
        code_of "$file" || continue
        grep_status -E 'import[[:space:]]+SwiftUI' "$CODE" || continue
        capture "$WORK/l14.out" 0 awk -v rule=L14 -v file="$file" -v root="$ROOT/" '
        function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
        { lines[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++) {
                if (lines[i] !~ /(^|[^A-Za-z0-9_.])(Button|Toggle|Image|TextField)[ \t]*(\(|\{)/) continue
                base = indent(lines[i]); window = lines[i]
                for (j = i + 1; j <= NR; j++) {
                    t = lines[j]; sub(/^[ \t]+/, "", t)
                    if (t == "") break
                    if (indent(lines[j]) > base || t ~ /^[.})]/) { window = window "\n" lines[j] } else break
                }
                if (window ~ /accessibilityLabel|accessibilityHidden\(true\)|Text\(|Label\(|decorative:/) continue
                if (window ~ /(Button|Toggle|TextField)[ \t]*\([ \t]*"/) continue
                f = file; sub(root, "", f)
                printf "%s %s:%d: SwiftUI control without a text label or accessibilityLabel (ES4)\n", rule, f, i
            }
        }' "$CODE" && emit_lines "$WORK/l14.out"
    done < "$LIST"
}

rule_L15() {
    local dir="$ROOT/Sources/Fabric" template="$ROOT/scripts/templates/main.swift" entries="" path status
    [[ -d "$dir" ]] || { finding L15 "$dir" 1 "Sources/Fabric does not exist"; return 0; }
    capture "$WORK/l15.raw" 0 find "$dir" -mindepth 1 && capture "$WORK/l15.list" 0 env LC_ALL=C sort "$WORK/l15.raw" || return 0
    while IFS= read -r path; do entries="$entries./${path#$dir/} "; done < "$WORK/l15.list"
    [[ "$entries" == "./main.swift " ]] || finding L15 "$dir" 1 "Sources/Fabric must contain exactly main.swift, found: $entries"
    if [[ ! -f "$template" ]]; then
        finding L15 "$template" 1 "the dispatch template is missing"
    elif [[ ! -f "$dir/main.swift" ]]; then
        finding L15 "$dir/main.swift" 1 "differs from scripts/templates/main.swift (BB G8, 1.4.1)"
    else
        cmp -s "$template" "$dir/main.swift"
        status=$?
        case $status in
            0) ;;
            1) finding L15 "$dir/main.swift" 1 "differs from scripts/templates/main.swift (BB G8, 1.4.1)" ;;
            *) internal_error "cmp exited with status $status" ;;
        esac
    fi
}

# Source targets that hold test code besides Tests/ (test support, harness, bench, host, test driver, probe): the
# scratch facility, not the per-user temporary folder, provides their folders (L16).
TEST_CODE_TARGETS="FabricTestScratch FabricTestScratchTesting FabricTestHarness FabricTestDoubles FabricTestTime FabricTestStore FabricTestServer FabricBench FabricHost FabricTestDriver FabricPlatformProbe"

# The message of every L16 finding.
L16_MESSAGE="system temporary folder in test code; take folders from FabricTestScratch (withScratchDirectory, .scratchDirectory) (BB 1.7)"
# APIs that name or create files in the system temporary folder, matched in code outside string literals.
L16_API='(^|[^A-Za-z0-9_])(temporaryDirectory|NSTemporaryDirectory|itemReplacementDirectory|mkdtemps?|mkstemps?|mkostemps?|tmpfile|tmpnam|tempnam|confstr)([^A-Za-z0-9_]|$)'
# Paths of the system temporary folders (/tmp, /var/tmp, the per-user /var/folders/.../T and their /private
# forms) wherever they stand in a string literal: a path of its own, a shell command, a multi-line script.
L16_PATH='(^|[^A-Za-z0-9_.~-])((/private)?(/var)?/tmp|(/private)?/var/folders)([^A-Za-z0-9_.-]|$)'
# The name of the per-user temporary folder (getconf, confstr), in code or strings.
L16_DARWIN='DARWIN_USER_TEMP_DIR'
# Reading TMPDIR in Swift, which is the system temporary folder whenever tests run outside scripts/test.sh:
# `getenv("TMPDIR")`, a subscript `["TMPDIR"]` that is not assigned to, one with a default
# (`environment["TMPDIR", default: ...]`) and a key compared with "TMPDIR" (`.first { $0.key == "TMPDIR" }`,
# `!=`, `~=`, `case "TMPDIR"`). Setting it for a child, `environment["TMPDIR"] = folder`, `"TMPDIR": folder`,
# `.merging(["TMPDIR": folder])` or `updateValue(folder, forKey: "TMPDIR")`, is how children are kept in a
# scratch folder and stays allowed.
L16_TMPDIR='getenv\([[:space:]]*"TMPDIR"|\[[[:space:]]*"TMPDIR"[[:space:]]*\]([[:space:]]*$|[[:space:]]*([^=[:space:]]|==))|\[[[:space:]]*"TMPDIR"[[:space:]]*,[[:space:]]*default[[:space:]]*:|(==|!=|~=)[[:space:]]*"TMPDIR"|"TMPDIR"[[:space:]]*(==|!=|~=)|(^|[^A-Za-z0-9_])case[[:space:]]+"TMPDIR"'
# A shell `mktemp` inside a string literal that puts its file in TMPDIR: no template after its options (up to the
# end of the string or the command: `;`, `|`, `&`, `)`, a backtick, a redirection), or `-t` / `--tmpdir`, which
# name a prefix inside TMPDIR. A template of its own (`mktemp -d "$WORK/x.XXXXXX"`, `mktemp -d \(folder)/x.XXXXXX`)
# is fine. Strings on one line read as one command line, so `["/usr/bin/mktemp", "-d", path]` keeps its template.
L16_MKTEMP_BARE='(^|[^A-Za-z0-9_.-])mktemp([[:space:]]+(-[A-Za-su-z]+|--[a-z-]+=[^[:space:]]*|--[a-su-z][a-z-]*))*[[:space:]]*($|[;|&)`<>]|[0-9]+[<>])'
L16_MKTEMP_PREFIX='(^|[^A-Za-z0-9_.-])mktemp([[:space:]]+-[^[:space:]]*)*[[:space:]]+(-[A-Za-z]*t|--tmpdir([[:space:]]|$))'
# A shell expansion of TMPDIR inside a string literal (`$TMPDIR`, `${TMPDIR}`, `${TMPDIR:-...}`), which a script
# run by /bin/sh -c or written out as a stand-in uses as the folder for its files. A file whose stand-ins read
# TMPDIR because the test checks the TMPDIR a tool hands its children is listed in scripts/tmpdir-allowlist.txt.
L16_SHELL_TMPDIR='\$\{?TMPDIR([^A-Za-z0-9_]|$)'
# The message of an L16 finding for a shell TMPDIR expansion, which the allowlist can lift.
L16_SHELL_MESSAGE="TMPDIR expansion in a string of test code; give the child a folder from FabricTestScratch, or list a test of the TMPDIR a tool hands its children in scripts/tmpdir-allowlist.txt (BB 1.7)"

# l16_split FILE: three views of a Swift file, line numbers preserved: $WORK/l16.code (comments removed, the
# contents of string literals blanked), $WORK/l16.strings (only the contents of string literals) and
# $WORK/l16.full (comments removed, strings kept). Unlike code_of it follows multi-line ("""), raw (#"..."#) and
# interpolated strings, so a /tmp inside a multi-line script or an API call inside \( ) is seen for what it is.
# Each interpolation reads as one `~` in the strings view: an unknown value, so `"\(scope.path)/tmp"` (a tmp
# folder inside a scratch scope) is no system path, as `~/tmp` is none, while `"/tmp\(name)"` still is one.
l16_split() {
    capture "$WORK/l16.code" 0 awk -v strings="$WORK/l16.strings" -v full="$WORK/l16.full" '
    function rep(text, count,    result) { result = ""; while (count-- > 0) result = result text; return result }
    BEGIN { printf "" > strings; printf "" > full }
    {
        line = $0; n = length(line); i = 1; code = ""; strs = ""; kept = ""
        while (i <= n) {
            c = substr(line, i, 1)
            top = sp > 0 ? kind[sp] : ""
            if (depth > 0) {
                if (substr(line, i, 2) == "/*") { depth++; i += 2 }
                else if (substr(line, i, 2) == "*/") { depth--; i += 2 }
                else { i++ }
                continue
            }
            if (top == "s" || top == "m") {
                h = rep("#", hashes[sp]); hl = length(h)
                if (top == "m" && substr(line, i, 3 + hl) == "\"\"\"" h) { sp--; code = code "\"\"\"" h; kept = kept "\"\"\"" h; i += 3 + hl; continue }
                if (top == "s" && substr(line, i, 1 + hl) == "\"" h) { sp--; code = code "\"" h; kept = kept "\"" h; i += 1 + hl; continue }
                if (c == "\\" && substr(line, i + 1, hl) == h) {
                    e = substr(line, i + 1 + hl, 1)
                    if (e == "(") { sp++; kind[sp] = "i"; parens[sp] = 1; code = code "\\" h "("; kept = kept "\\" h "("; strs = strs "~"; i += 2 + hl; continue }
                    strs = strs c e; code = code "  "; kept = kept c h e; i += 2 + hl; continue
                }
                strs = strs c; code = code " "; kept = kept c; i++; continue
            }
            if (substr(line, i, 2) == "//") { break }
            if (substr(line, i, 2) == "/*") { depth = 1; i += 2; continue }
            if (c == "#" || c == "\"") {
                j = i; while (substr(line, j, 1) == "#") { j++ }
                if (substr(line, j, 1) == "\"") {
                    h = substr(line, i, j - i); sp++; hashes[sp] = j - i
                    if (substr(line, j, 3) == "\"\"\"") { kind[sp] = "m"; q = "\"\"\"" } else { kind[sp] = "s"; q = "\"" }
                    code = code h q; kept = kept h q; strs = strs " "; i = j + length(q); continue
                }
            }
            if (top == "i") {
                if (c == "(") { parens[sp]++ }
                else if (c == ")" && --parens[sp] == 0) { sp--; code = code c; kept = kept c; i++; continue }
            }
            code = code c; kept = kept c; i++
        }
        # Single-line strings and their interpolations end with the line (the compiler reports an unterminated one).
        while (sp > 0 && kind[sp] != "m") { sp-- }
        print code
        print strs > strings
        print kept > full
    }' "$1"
}

# l16_report REGEX VIEW FILE: one L16 finding per line of VIEW matching REGEX, reported against FILE.
l16_report() {
    grep_hits "$WORK/hits.l16" "$1" "$2" && report_hits L16 "$3" "$WORK/hits.l16" "$L16_MESSAGE"
}

# l16_scan FILE: the L16 findings of one Swift file.
l16_scan() {
    l16_split "$1" || return 0
    l16_report "$L16_API" "$WORK/l16.code" "$1"
    l16_report "$L16_PATH|$L16_DARWIN" "$WORK/l16.strings" "$1"
    l16_report "$L16_DARWIN" "$WORK/l16.code" "$1"
    l16_report "$L16_TMPDIR" "$WORK/l16.full" "$1"
    l16_report "$L16_MKTEMP_BARE|$L16_MKTEMP_PREFIX" "$WORK/l16.strings" "$1"
    if ! in_allowlist "$1" tmpdir-allowlist.txt; then
        grep_hits "$WORK/hits.l16" "$L16_SHELL_TMPDIR" "$WORK/l16.strings" \
            && report_hits L16 "$1" "$WORK/hits.l16" "$L16_SHELL_MESSAGE"
    fi
}

# l16_scan_python FILE: the L16 findings of one Python counterpart: system temporary paths outside comment lines.
# Python's tempfile is fine there, because the harness starts every peer with TMPDIR in its run folder.
l16_scan_python() {
    capture "$WORK/l16.python" 0 sed -E 's/^[[:space:]]*#.*$//' "$1" || return 0
    l16_report "$L16_PATH|$L16_DARWIN" "$WORK/l16.python" "$1"
}

rule_L16() {
    local file target
    swift_list Tests || return 0
    while IFS= read -r file; do l16_scan "$file"; done < "$LIST"
    for target in $TEST_CODE_TARGETS; do
        swift_list "Sources/$target" || continue
        while IFS= read -r file; do l16_scan "$file"; done < "$LIST"
    done
    if [[ -d "$ROOT/Tests" ]]; then
        capture "$WORK/l16.pylist" 0 find "$ROOT/Tests" -name '*.py' -not -path '*/Fixtures/*' -not -path '*/__pycache__/*' || return 0
        while IFS= read -r file; do l16_scan_python "$file"; done < "$WORK/l16.pylist"
    fi
}

# L17 Design tokens (DESIGN.md 2.1, 5.5; CR-W14-31): outside Sources/FabricUI/Design/, no file of FabricUI or
# FabricAppRole names a literal colour, font size or SF Symbol for a role of DESIGN.md section 2. Colours: AppKit's
# named colours (`NSColor.systemRed`, `.labelColor`, `NSColor.white`), `NSColor` and `CGColor` built from number
# literals, SwiftUI's `Color.red`, `Color(red:)` and `.foregroundStyle(.red)`; SwiftUI's hierarchical styles
# (`.secondary`) stay allowed, they are the system's own. Font sizes: `ofSize:`, `pointSize:`, `.system(size:` and
# `withSize(` with a number literal. Symbols: a string literal passed as `systemSymbolName:`, `systemImage:`,
# `systemName:` or `symbolName:`. Each goes through `FabricColor`, `FabricFont`, `FabricMetric` or `FabricSymbol`.
L17_COLOUR_NAMES='system(Red|Orange|Yellow|Green|Mint|Teal|Cyan|Blue|Indigo|Purple|Pink|Brown|Gray|Fill)|(secondary|tertiary|quaternary)SystemFill|(label|secondaryLabel|tertiaryLabel|quaternaryLabel|controlAccent|separator|link|textBackground|windowBackground|findHighlight|placeholderText|controlBackground|selectedContentBackground|underPageBackground|textColor|headerText|controlText)Color'
L17_COLOUR="(^|[^A-Za-z0-9_])(NSColor)?\\.(${L17_COLOUR_NAMES})([^A-Za-z0-9_]|$)|NSColor\\.(white|black|red|green|blue|orange|yellow|gray|purple|brown|cyan|magenta|darkGray|lightGray)([^A-Za-z0-9_]|$)|(NSColor|CGColor)[[:space:]]*\\([[:space:]]*(srgbRed|red|calibratedRed|deviceRed|displayP3Red|white|calibratedWhite|deviceWhite|genericGamma22White|hue|calibratedHue|deviceHue|gray|genericGrayGamma2_2Gray)[[:space:]]*:[[:space:]]*[0-9.]|(^|[^A-Za-z0-9_])Color\\.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|primary|secondary|accentColor)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])Color[[:space:]]*\\([[:space:]]*(red|white|hue|\\.sRGB|\\.displayP3)|\\.(foregroundStyle|foregroundColor|tint|background|fill|stroke)[[:space:]]*\\([[:space:]]*\\.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|accentColor)([^A-Za-z0-9_]|$)"
L17_FONT='ofSize:[[:space:]]*[0-9.]|pointSize:[[:space:]]*[0-9.]|\.system\([[:space:]]*size:[[:space:]]*[0-9.]|withSize\([[:space:]]*[0-9.]'
L17_SYMBOL='(systemSymbolName|systemImage|systemName|symbolName)[[:space:]]*:[[:space:]]*"'

rule_L17() {
    local file
    for dir in Sources/FabricUI Sources/FabricAppRole; do
        swift_list "$dir" || return 0
        while IFS= read -r file; do
            case "${file#$ROOT/}" in Sources/FabricUI/Design/*) continue ;; esac
            nostr_of "$file" || continue
            grep_hits "$WORK/hits.l17c" "$L17_COLOUR" "$NOSTR" \
                && report_hits L17 "$file" "$WORK/hits.l17c" "literal colour outside Sources/FabricUI/Design/; use a FabricColor role (DESIGN.md 2.6)"
            grep_hits "$WORK/hits.l17f" "$L17_FONT" "$NOSTR" \
                && report_hits L17 "$file" "$WORK/hits.l17f" "literal font size outside Sources/FabricUI/Design/; use a FabricFont role (DESIGN.md 2.2)"
            code_of "$file" || continue
            grep_hits "$WORK/hits.l17s" "$L17_SYMBOL" "$CODE" \
                && report_hits L17 "$file" "$WORK/hits.l17s" "literal SF Symbol name outside Sources/FabricUI/Design/; use a FabricSymbol role (DESIGN.md 2.8)"
        done < "$LIST"
    done
}

DESCRIPTOR_LIMIT="$(ulimit -n)" || internal_error "cannot read the descriptor limit"
case "$DESCRIPTOR_LIMIT" in
    unlimited) ;;
    *[!0-9]* | "") internal_error "unreadable descriptor limit: $DESCRIPTOR_LIMIT" ;;
    *) [[ $DESCRIPTOR_LIMIT -ge $MIN_DESCRIPTORS ]] || internal_error "ulimit -n is $DESCRIPTOR_LIMIT, lint needs at least $MIN_DESCRIPTORS" ;;
esac

if [[ $ERRORS -eq 0 ]]; then
    for rule in L1 L2 L3 L4 L5 L6 L7 L8 L9 L10 L11 L12 L13 L14 L15 L16 L17; do
        wants "$rule" && "rule_$rule"
    done
fi

if [[ $ERRORS -gt 0 ]]; then
    echo "lint: $ERRORS internal error(s); the run proves nothing" >&2
    exit 70
fi
if [[ $FINDINGS -gt 0 ]]; then
    echo "lint: $FINDINGS finding(s)" >&2
    exit 1
fi
echo "lint: clean" >&2
