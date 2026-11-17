#!/usr/bin/env bash
# Passes only if every secret and user-text wrapper fails to compile when logged (BB 7.3, 7.6, F14).
#
# For each wrapper type the script type-checks a snippet that interpolates a value of the type into both loggers a
# Fabric call site could reach: an os.Logger call and the production path, the `Log` facade's `LogMessage`
# (`Log.platform.debug("\(value)")`, CR-W13-134). Both lines must fail, and fail for the reason F14 records: the
# compiler's complaint that the type "requires" a CustomStringConvertible conformance it does not have. A line that
# compiles fails the check (`compiles inside a logger` for os.Logger, `compiles inside Log` for the facade), and so
# does a line that fails for any other reason (a missing module, a missing type), because it would prove nothing. A
# control snippet that logs a String through both must compile, which proves the toolchain flags work and that
# FabricCore's facade is visible to the snippets.
#
# Every snippet is checked by one `swiftc -typecheck` run: one file per table module (imports are per file, so a
# type name two modules share is never ambiguous) with one function per wrapper, plus the control file. Each
# diagnostic names its file and line, which name the wrapper (or the control) and the logger it belongs to. The driver
# runs one frontend per file and, by default, stops scheduling the others after the first file with an error, which
# every wrapper file has; `-continue-building-after-errors` makes it check every file. A module that cannot be
# imported stops the compiler before it checks anything else, so its wrappers fail as unexpected and the run is
# repeated once without that module's file, which keeps every other verdict exact.
#
# Usage: scripts/check-unloggable.sh [--table FILE | --symbol-graphs DIR [--graphs-only]] [--modules-dir DIR]...
#                                    [--package-name NAME]
#
# FABRIC_SCRATCH_PATH selects the SwiftPM build folder, as for scripts/test.sh.
#
#   --table FILE         wrapper table, one `<Module> <Type> [<Type>...]` line per module (`#` comments); only these
#                        types are checked, imported with a plain `import`
#   --symbol-graphs DIR  the default: the table is taken from the code. Every type of a shipped module that holds a
#                        secret, as scripts/lib/secret-holders.jq reads it from the symbol graphs the debug build wrote
#                        into DIR (default: the package's `.build/symbolgraphs`, Package.swift), plus the rows of the
#                        table below. A type a snippet can name is checked by the compiler through `@testable import`
#                        (so the modules must be a debug build, which SwiftPM compiles for testing); a private,
#                        fileprivate or generic one by its conformances in the graphs: it must declare none that prints
#                        it (CustomStringConvertible, CustomDebugStringConvertible, LosslessStringConvertible,
#                        TextOutputStreamable, Encodable, PublicLogValue, a `description` of an NSObject subclass). A
#                        new type that holds a key fails here until it is unloggable; nobody has to add it to a list.
#   --sources-root DIR   the folder whose Sources the graphs' locations are under (default: this repository; lint
#                        passes its --root, a fixture's copy in lint's tests)
#   --graphs-only        judge every holder by its conformances in the graphs and compile nothing: lint's own fixtures,
#                        which have graphs and no modules (lint L49 passes it only for a root without Package.swift)
#
# Every failure names the type and, when the table came from the graphs, its declaration (`(<file>:<line>)`), which
# lint L49 reports the finding at.
#   --modules-dir DIR    a folder holding compiled .swiftmodule files, given once per folder: the table's modules and
#                        FabricCore, whose facade every snippet logs through (default: the SwiftPM build of the
#                        table's modules and FabricCore)
#   --package-name NAME  `-package-name` for the snippets, so `package` types (the wrappers, `Log`) are visible
#                        (default: the name SwiftPM gives the package: the repository folder name in lower case,
#                        every character outside [a-z0-9_] replaced by `_`, so `Verify-Copy.v2` becomes
#                        `verify_copy_v2`)
#
# The table below lists only the unloggable types the code cannot tell from holding a secret: sealed bytes, the text a
# person sends, and agent access's rows (agent access 5.1, 13; CR-W12-55), what carries an agent's arguments, results
# and raw lines: FabricJSON's `JSONValue` and `JSONView`, and the relay's frames `BridgeFrame` and `AgentFrame`, whose
# bytes are MCP lines and file contents. Every key, token and secret wrapper, and every type holding one, comes from
# the symbol graphs.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="${FABRIC_SWIFTPM_CACHE:-$REPO_ROOT/.tools/swiftpm-cache}"
SCRATCH_ARGS=()
[[ -n "${FABRIC_SCRATCH_PATH:-}" ]] && SCRATCH_ARGS=(--scratch-path "$FABRIC_SCRATCH_PATH")

DEFAULT_TABLE='
FabricStore SealedBlob
FabricE2EE OutgoingContent
FabricJSON JSONValue JSONView
FabricMCPRelay BridgeFrame AgentFrame
'

# Modules that never ship (test support and tools): their types are not checked.
TEST_SUPPORT='^(FabricTest|FabricMCPTesting$|FabricAgentAccessFixtures$|FabricHostKit$|FabricBench$|FabricPlatformProbe$)'

TABLE_FILE=""
GRAPHS_DIR=""
GRAPHS_ONLY=0
SOURCES_ROOT="$REPO_ROOT"
MODULES_DIRS=()
PACKAGE_NAME="$(basename "$REPO_ROOT" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g')"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --table) TABLE_FILE="$2"; shift 2 ;;
        --symbol-graphs) GRAPHS_DIR="$2"; shift 2 ;;
        --graphs-only) GRAPHS_ONLY=1; shift ;;
        --sources-root) SOURCES_ROOT="$(cd "$2" && pwd -P)" || exit 64; shift 2 ;;
        --modules-dir) MODULES_DIRS+=("$2"); shift 2 ;;
        --package-name) PACKAGE_NAME="$2"; shift 2 ;;
        *) echo "check-unloggable: unknown argument $1" >&2; exit 64 ;;
    esac
done

[[ -n "$TABLE_FILE" && -n "$GRAPHS_DIR" ]] && { echo "check-unloggable: --table and --symbol-graphs exclude each other" >&2; exit 64; }
[[ -n "$TABLE_FILE" && $GRAPHS_ONLY == 1 ]] && { echo "check-unloggable: --graphs-only needs the table from the graphs" >&2; exit 64; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fabric-unloggable.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

STATUS=0
IMPORT="import"
if [[ -n "$TABLE_FILE" ]]; then
    TABLE="$(cat "$TABLE_FILE")"
else
    # The table from the code: the holders the graphs show, the named ones checked by the compiler below, the others
    # judged here by their conformances.
    IMPORT="@testable import"
    GRAPHS_DIR="${GRAPHS_DIR:-$REPO_ROOT/.build/symbolgraphs}"
    GRAPHS=("$GRAPHS_DIR"/*.symbols.json)
    [[ -f "${GRAPHS[0]}" ]] || { echo "check-unloggable: no symbol graph in $GRAPHS_DIR; build the package in debug first" >&2; exit 1; }
    jq -r -s --arg sources "file://$SOURCES_ROOT/Sources" --arg skip "$TEST_SUPPORT" -f "$SCRIPT_DIR/lib/secret-holders.jq" \
        "${GRAPHS[@]}" >"$WORK/holders.tsv" || { echo "check-unloggable: reading the symbol graphs failed" >&2; exit 1; }
    # The derivation proves nothing unless it found the root every key lives in.
    awk -F'\t' '$1 == "FabricCore" && $2 == "SecretBytes" { found = 1 } END { exit !found }' "$WORK/holders.tsv" || {
        echo "check-unloggable: the graphs in $GRAPHS_DIR show no FabricCore.SecretBytes, so no holder can be found" >&2
        exit 1
    }
    echo "check-unloggable: $(wc -l <"$WORK/holders.tsv" | tr -d ' ') types hold a secret ($(awk -F'\t' '$3 == "named"' "$WORK/holders.tsv" | wc -l | tr -d ' ') checked by the compiler)" >&2
    while IFS=$'\t' read -r module type naming prints location kind; do
        [[ "$naming" == unnamed || $GRAPHS_ONLY == 1 ]] || continue
        if [[ "$prints" == - ]]; then
            if [[ "$naming" == unnamed ]]; then
                echo "check-unloggable: $module.$type is unloggable (not nameable outside its file; no printable conformance)" >&2
            else
                echo "check-unloggable: $module.$type is unloggable (no printable conformance; not compiled)" >&2
            fi
        else
            echo "check-unloggable: $module.$type ($location) holds a secret and conforms to $prints" >&2
            STATUS=1
        fi
    done <"$WORK/holders.tsv"
    # Objective-C subclasses with no printable conformance of their own: a logger prints NSObject's `description`,
    # the class name and an address, and nothing the object holds.
    awk -F'\t' '$3 == "named" && $4 == "-" && $6 == "objc" { print $1, $2 }' "$WORK/holders.tsv" >"$WORK/objc.txt"
    if [[ $GRAPHS_ONLY == 1 ]]; then
        exit $STATUS
    fi
    TABLE="$(echo "$DEFAULT_TABLE"; awk -F'\t' '$3 == "named" { print $1, $2 }' "$WORK/holders.tsv")"
fi
TABLE="$(echo "$TABLE" | sed -E 's/#.*//' | awk 'NF > 0' | awk '{ if (!($1 in types)) order[++n] = $1; for (i = 2; i <= NF; i++) types[$1] = types[$1] " " $i }
    END { for (k = 1; k <= n; k++) print order[k] types[order[k]] }')"
[[ -n "$TABLE" ]] || { echo "check-unloggable: the wrapper table is empty" >&2; exit 1; }

# The facade every snippet logs through lives in FabricCore, so the default build always includes it.
if [[ ${#MODULES_DIRS[@]} -eq 0 ]]; then
    cd "$REPO_ROOT" || exit 1
    for module in $({ echo FabricCore; echo "$TABLE" | awk '{print $1}'; } | sort -u); do
        swift build --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --target "$module" >"$WORK/build.log" 2>&1 || {
            echo "check-unloggable: building $module failed" >&2
            tail -n 5 "$WORK/build.log" >&2
            exit 1
        }
    done
    MODULES_DIRS=("$(swift build --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --show-bin-path)")
fi

# The compiler runs inside the work folder on relative file names, so every diagnostic starts with the name of the
# file it concerns exactly as written here (`module-FabricCore.swift:4:27: error: ...`).
SEARCH=()
for folder in "${MODULES_DIRS[@]}"; do
    [[ -d "$folder" ]] && folder="$(cd "$folder" && pwd -P)"
    # The folder's frameworks (WebRTC) too: `@testable import` loads what a module imports internally.
    SEARCH+=(-I "$folder" -F "$folder")
    # The module maps the build generated for C targets without their own (FabricWebRTCAudio): beside the products in
    # the Swift Build layout (`out/Intermediates.noindex/GeneratedModuleMaps`), in each target's folder in SwiftPM's.
    for map in "$folder"/../../Intermediates.noindex/GeneratedModuleMaps/*.modulemap "$folder"/*.build/module.modulemap; do
        [[ -f "$map" ]] && SEARCH+=(-Xcc "-fmodule-map-file=$map")
    done
done
# The C modules the Swift modules import (FabricCore's FabricCrashFile): each C target that checks in a module map
# beside its header, which a client's compiler must find to load a module that imports it.
for map in "$REPO_ROOT"/Sources/*/include/module.modulemap; do
    [[ -f "$map" ]] && SEARCH+=(-I "$(dirname "$map")")
done
FLAGS=(-typecheck -swift-version 6 -package-name "$PACKAGE_NAME" "${SEARCH[@]}" -diagnostic-style llvm
    -enable-upcoming-feature ExistentialAny -enable-upcoming-feature InternalImportsByDefault
    -enable-upcoming-feature MemberImportVisibility -continue-building-after-errors)

# The control file: logging a String must compile through os.Logger and through the facade, and so must a value
# marked safe to print shown in clear and any value's shape (`\(cases:)`).
cat > "$WORK/control.swift" <<'SWIFT'
import os
import FabricCore

func control(_ value: String) {
    Logger(subsystem: "check", category: "control").debug("\(value)")
    Log.platform.debug("\(value)")
    Log.platform.debug("\(7, privacy: .public) \(cases: value)")
}
SWIFT

# The public file (requirement 8, "Logging"): a CustomStringConvertible type that is not marked `PublicLogValue` must
# not compile in a `.public` interpolation of `Log`, whose general overload has no `.public`. Line 8 logs it.
cat > "$WORK/public.swift" <<'SWIFT'
import FabricCore

struct Described: CustomStringConvertible {
    var description: String { "described" }
}

func publicDescribed(_ value: Described) {
    Log.platform.debug("\(value, privacy: .public)")
}
SWIFT

# One file per module (line 2 imports it, line 3 the facade's FabricCore), one function per wrapper whose two lines
# log the value through os.Logger and through `Log`. wrappers.txt holds `<file>:<line> <module> <type> <part>` for
# each line of each function: `signature` (the declaration, where a missing type is reported), `logger` and `facade`.
: > "$WORK/wrappers.txt"
FILES=()
index=0
while IFS= read -r line; do
    module="$(echo "$line" | awk '{print $1}')"
    file="module-$module.swift"
    # A table from the graphs names each type by its module, since two modules can declare one name (FabricCore and
    # FabricCrypto both have a MegolmSessionId); a given table names types as its file writes them.
    QUALIFY=""
    [[ -z "$TABLE_FILE" ]] && QUALIFY="$module."
    printf 'import os\n%s %s\nimport FabricCore\n' "$IMPORT" "$module" > "$WORK/$file"
    number=3
    for type in $(echo "$line" | cut -d' ' -f2-); do
        index=$((index + 1))
        printf '\nfunc log%d(_ value: %s) {\n    Logger(subsystem: "check", category: "wrapper").debug("\\(value)")\n    Log.platform.debug("\\(value)")\n}\n' \
            "$index" "$QUALIFY$type" >> "$WORK/$file"
        echo "$file:$((number + 2)) $module $type signature" >> "$WORK/wrappers.txt"
        echo "$file:$((number + 3)) $module $type logger" >> "$WORK/wrappers.txt"
        echo "$file:$((number + 4)) $module $type facade" >> "$WORK/wrappers.txt"
        number=$((number + 5))
    done
    FILES+=("$file")
done <<<"$TABLE"

# typecheck FILE...: one swiftc run over the control and FILE..., its diagnostics in $WORK/out.log.
typecheck() {
    (cd "$WORK" && swiftc "${FLAGS[@]}" public.swift control.swift "$@") >"$WORK/out.log" 2>&1
}

# errors_at LOCATION: the error lines of out.log at `<file>:<line>`.
errors_at() {
    awk -v at="$1:" 'index($0, at) == 1 && index($0, ": error: ") > 0' "$WORK/out.log"
}

typecheck "${FILES[@]}"
# A module the compiler cannot import ends the run before anything else is checked: its wrappers fail as unexpected,
# and the other files are checked again without it.
MISSING="$(grep -E '^module-[^:]+\.swift:2:[0-9]+: error: ' "$WORK/out.log" | sed -E 's/^module-([^:]+)\.swift:.*/\1/' | sort -u)"
if [[ -n "$MISSING" ]]; then
    REMAINING=()
    for file in "${FILES[@]}"; do
        module="${file#module-}"
        module="${module%.swift}"
        if echo "$MISSING" | grep -qxF "$module"; then
            reason="$(errors_at "$file:2" | head -n 1)"
            for type in $(awk -v m="$module" '$2 == m {print $3}' "$WORK/wrappers.txt" | awk '!seen[$0]++'); do
                echo "check-unloggable: $module.$type failed for an unexpected reason:" >&2
                echo "$reason" >&2
            done
            STATUS=1
        else
            REMAINING+=("$file")
        fi
    done
    typecheck ${REMAINING[@]+"${REMAINING[@]}"}
fi

if grep -qE '^<unknown>:0: error: ' "$WORK/out.log"; then
    echo "check-unloggable: the compiler stopped before checking any file, so the check proves nothing" >&2
    grep -E '^<unknown>:0: error: ' "$WORK/out.log" | sort -u | head -n 5 >&2
    exit 1
fi
if grep -qE '^control\.swift:[0-9]+:[0-9]+: error: ' "$WORK/out.log"; then
    echo "check-unloggable: the control snippet does not compile, so the check proves nothing" >&2
    grep -E '^control\.swift:' "$WORK/out.log" | head -n 5 >&2
    exit 1
fi

# The verdict of each wrapper from the errors on its lines: unexpected when its declaration carries an error (the type
# is missing) or a logging line carries an error other than the conformance complaint; compiling when a logging line
# carries no error; unloggable only when both logging lines carry the complaint. Each wrapper in the order wrappers.txt
# first names it; the error lines of a location are out.log's lines that start with `<file>:<line>:` and carry
# `: error: `, in out.log's order. One pass over both files: the shell loop it replaces started about ten awk and grep
# processes per wrapper, 110 s of lint's L49 on a loaded Mac (2026-11-16) for the same messages in the same order.
VERDICT="$(/usr/bin/python3 -I - "$WORK" "$MISSING" <<'PY'
import os, sys
work, missing = sys.argv[1], set(sys.argv[2].split())
rows = [line.split() for line in open(os.path.join(work, "wrappers.txt"), encoding="utf-8", errors="replace") if line.strip()]
log = open(os.path.join(work, "out.log"), encoding="utf-8", errors="replace").read().split("\n")
errors_by_location = {}
for line in log:
    if ": error: " in line:
        parts = line.split(":", 2)
        if len(parts) >= 3:
            errors_by_location.setdefault(parts[0] + ":" + parts[1], []).append(line)
def errors_of(module, kind, part):
    found = []
    for location, m, t, p in rows:
        if m == module and t == kind and p == part:
            found.extend(errors_by_location.get(location, []))
    return found
objc = set()
if os.path.exists(os.path.join(work, "objc.txt")):
    objc = {line.rstrip("\n") for line in open(os.path.join(work, "objc.txt"), encoding="utf-8", errors="replace")}
declared = {}
if os.path.exists(os.path.join(work, "holders.tsv")):
    for line in open(os.path.join(work, "holders.tsv"), encoding="utf-8", errors="replace"):
        fields = line.rstrip("\n").split("\t")
        if len(fields) >= 2:
            declared.setdefault((fields[0], fields[1]), " (%s)" % (fields[4] if len(fields) >= 5 else ""))
say = lambda text: sys.stderr.write(text + "\n")
status, seen = 0, set()
for _, module, kind, _ in rows:
    if (module, kind) in seen:
        continue
    seen.add((module, kind))
    if module in missing:
        continue
    signature = errors_of(module, kind, "signature")
    if signature:
        say(f"check-unloggable: {module}.{kind} failed for an unexpected reason:")
        for line in signature[:3]: say(line)
        status = 1
        continue
    if f"{module} {kind}" in objc and not errors_of(module, kind, "logger") and not errors_of(module, kind, "facade"):
        say(f"check-unloggable: {module}.{kind} logs only its class name and address (an NSObject subclass without a description of its own)")
        continue
    unloggable = True
    for part in ("logger", "facade"):
        errors = errors_of(module, kind, part)
        if not errors:
            place = declared.get((module, kind), "")
            say(f"check-unloggable: {module}.{kind}{place} compiles inside " + ("a logger" if part == "logger" else "Log"))
            unloggable = False
        elif not any(f"requires that '{kind}' conform to" in line for line in errors):
            say(f"check-unloggable: {module}.{kind} failed for an unexpected reason:")
            for line in errors[:3]: say(line)
            unloggable = False
    if unloggable:
        say(f"check-unloggable: {module}.{kind} is unloggable")
    else:
        status = 1
print(status)
PY
)" || { echo "check-unloggable: internal error: the verdict pass failed" >&2; exit 1; }
[[ "$VERDICT" == 1 ]] && STATUS=1

# The public verdict: the line must fail, for want of the `PublicLogValue` conformance (or as no overload matching).
PUBLIC_ERRORS="$(errors_at public.swift:8)"
if [[ -z "$PUBLIC_ERRORS" ]]; then
    echo "check-unloggable: a type not marked PublicLogValue compiles in a .public interpolation of Log" >&2
    STATUS=1
elif ! echo "$PUBLIC_ERRORS" | grep -qE "conform to 'PublicLogValue'|no exact matches in call to instance method 'appendInterpolation'"; then
    echo "check-unloggable: the public snippet failed for an unexpected reason:" >&2
    echo "$PUBLIC_ERRORS" | head -n 3 >&2
    STATUS=1
else
    echo "check-unloggable: a type not marked PublicLogValue does not compile in a .public interpolation of Log" >&2
fi
exit $STATUS
