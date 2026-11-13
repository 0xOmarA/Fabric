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
# Usage: scripts/check-unloggable.sh [--table FILE] [--modules-dir DIR]... [--package-name NAME]
#
# FABRIC_SCRATCH_PATH selects the SwiftPM build folder, as for scripts/test.sh.
#
#   --table FILE         wrapper table, one `<Module> <Type> [<Type>...]` line per module (`#` comments);
#                        default: the table below
#   --modules-dir DIR    a folder holding compiled .swiftmodule files, given once per folder: the table's modules and
#                        FabricCore, whose facade every snippet logs through (default: the SwiftPM build of the
#                        table's modules and FabricCore)
#   --package-name NAME  `-package-name` for the snippets, so `package` types (the wrappers, `Log`) are visible
#                        (default: the name SwiftPM gives the package: the repository folder name in lower case,
#                        every character outside [a-z0-9_] replaced by `_`, so `Verify-Copy.v2` becomes
#                        `verify_copy_v2`)
#
# The default table lists the wrappers of BB 7.3. Owners of further unloggable types (EI's custody types, ES's
# SignallingPayload and IceCredential) request lines here. Agent access's rows (agent access 5.1, 13; CR-W12-55) cover
# what carries an agent's arguments, results and raw lines: FabricJSON's `JSONValue` and `JSONView`, and the relay's
# frames `BridgeFrame` and `AgentFrame`, whose bytes are MCP lines and file contents.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="${FABRIC_SWIFTPM_CACHE:-$REPO_ROOT/.tools/swiftpm-cache}"
SCRATCH_ARGS=()
[[ -n "${FABRIC_SCRATCH_PATH:-}" ]] && SCRATCH_ARGS=(--scratch-path "$FABRIC_SCRATCH_PATH")

DEFAULT_TABLE='
FabricCore AccessToken IdentityAccessToken RefreshToken OAuthClientSecret SecretBytes Passphrase RecoveryKeyText UserText
FabricStore SealedBlob DerivedKey
FabricAccount SealingItem CreatedSealingKey
FabricE2EE DecryptedPayload PrivateKeyMaterial StoredOlmAccount NewOlmAccount StoredPreKey NewPreKey StoredOlmSession StoredOutboundSession NewOutboundSession StoredInboundSession NewInboundSession StoredPrivateKey OlmInbound StoredDecryptedEvent DecryptedEvent InboundCopy OutgoingContent FlowSecrets StoredFlow UnlockedSecretStorageKey PreparedIdentityOperation
FabricJSON JSONValue JSONView
FabricMCPRelay BridgeFrame AgentFrame
FabricCrypto OlmAccountSecrets OlmSessionState OlmRatchet OlmActiveRatchet OlmInactiveRatchet OlmChainKey OlmReceivingChain OlmSkippedKey MegolmOutboundState MegolmInboundState MegolmRatchet MegolmSessionKey MegolmExportedKey Curve25519PrivateKey Ed25519PrivateKey AES256Key SecretStorageKey BackupPrivateKey SasSharedSecret AttachmentKey VerifiedKeyExport
'

TABLE_FILE=""
MODULES_DIRS=()
PACKAGE_NAME="$(basename "$REPO_ROOT" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g')"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --table) TABLE_FILE="$2"; shift 2 ;;
        --modules-dir) MODULES_DIRS+=("$2"); shift 2 ;;
        --package-name) PACKAGE_NAME="$2"; shift 2 ;;
        *) echo "check-unloggable: unknown argument $1" >&2; exit 64 ;;
    esac
done

if [[ -n "$TABLE_FILE" ]]; then TABLE="$(cat "$TABLE_FILE")"; else TABLE="$DEFAULT_TABLE"; fi
TABLE="$(echo "$TABLE" | sed -E 's/#.*//' | awk 'NF > 0')"
[[ -n "$TABLE" ]] || { echo "check-unloggable: the wrapper table is empty" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fabric-unloggable.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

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
    SEARCH+=(-I "$folder")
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
    printf 'import os\nimport %s\nimport FabricCore\n' "$module" > "$WORK/$file"
    number=3
    for type in $(echo "$line" | cut -d' ' -f2-); do
        index=$((index + 1))
        printf '\nfunc log%d(_ value: %s) {\n    Logger(subsystem: "check", category: "wrapper").debug("\\(value)")\n    Log.platform.debug("\\(value)")\n}\n' \
            "$index" "$type" >> "$WORK/$file"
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

STATUS=0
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

if grep -qE '^control\.swift:[0-9]+:[0-9]+: error: ' "$WORK/out.log"; then
    echo "check-unloggable: the control snippet does not compile, so the check proves nothing" >&2
    grep -E '^control\.swift:' "$WORK/out.log" | head -n 5 >&2
    exit 1
fi

# errors_of MODULE TYPE PART: the error lines on that line of the wrapper's function (of each, for a row listed twice).
errors_of() {
    awk -v m="$1" -v t="$2" -v p="$3" '$2 == m && $3 == t && $4 == p {print $1}' "$WORK/wrappers.txt" | while read -r location; do
        errors_at "$location"
    done
}

# The verdict of each wrapper from the errors on its lines: unexpected when its declaration carries an error (the type
# is missing) or a logging line carries an error other than the conformance complaint; compiling when a logging line
# carries no error; unloggable only when both logging lines carry the complaint.
while read -r module type; do
    echo "$MISSING" | grep -qxF "$module" && continue
    signature="$(errors_of "$module" "$type" signature)"
    if [[ -n "$signature" ]]; then
        echo "check-unloggable: $module.$type failed for an unexpected reason:" >&2
        echo "$signature" | head -n 3 >&2
        STATUS=1
        continue
    fi
    unloggable=1
    for part in logger facade; do
        errors="$(errors_of "$module" "$type" "$part")"
        if [[ -z "$errors" ]]; then
            if [[ "$part" == logger ]]; then
                echo "check-unloggable: $module.$type compiles inside a logger" >&2
            else
                echo "check-unloggable: $module.$type compiles inside Log" >&2
            fi
            unloggable=0
        elif ! echo "$errors" | grep -qF "requires that '$type' conform to"; then
            echo "check-unloggable: $module.$type failed for an unexpected reason:" >&2
            echo "$errors" | head -n 3 >&2
            unloggable=0
        fi
    done
    if [[ $unloggable == 1 ]]; then
        echo "check-unloggable: $module.$type is unloggable" >&2
    else
        STATUS=1
    fi
done < <(awk '{print $2, $3}' "$WORK/wrappers.txt" | awk '!seen[$0]++')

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
