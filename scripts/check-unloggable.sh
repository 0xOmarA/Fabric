#!/usr/bin/env bash
# Passes only if every secret and user-text wrapper fails to compile when logged (BB 7.3, 7.6, F14).
#
# For each wrapper type the script type-checks a snippet that interpolates a value of the type into an
# os.Logger call. The snippet must fail, and fail for the reason F14 records: the compiler's complaint that
# the type "requires" a CustomStringConvertible conformance it does not have. A snippet that fails for any
# other reason (a missing module, a missing type) fails the check too, because it would prove nothing. A
# control snippet that logs a String must compile, which proves the toolchain flags work.
#
# Every snippet is checked by one `swiftc -typecheck` run: one file per table module (imports are per file, so a
# type name two modules share is never ambiguous) with one function per wrapper, plus the control file. Each
# diagnostic names its file and line, which name the wrapper (or the control) it belongs to. A module that cannot
# be imported stops the compiler before it checks anything else, so its wrappers fail as unexpected and the run
# is repeated once without that module's file, which keeps every other verdict exact.
#
# Usage: scripts/check-unloggable.sh [--table FILE] [--modules-dir DIR] [--package-name NAME]
#
# FABRIC_SCRATCH_PATH selects the SwiftPM build folder, as for scripts/test.sh.
#
#   --table FILE         wrapper table, one `<Module> <Type> [<Type>...]` line per module (`#` comments);
#                        default: the table below
#   --modules-dir DIR    folder holding the compiled .swiftmodule files (default: the SwiftPM build of the
#                        modules in the table)
#   --package-name NAME  `-package-name` for the snippets, so `package` types are visible (default: the name
#                        SwiftPM gives the package: the repository folder name in lower case, every character
#                        outside [a-z0-9_] replaced by `_`, so `Verify-Copy.v2` becomes `verify_copy_v2`)
#
# The default table lists the wrappers of BB 7.3. Owners of further unloggable types (EI's custody types, ES's
# SignallingPayload and IceCredential) request lines here.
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
FabricCrypto OlmAccountSecrets OlmSessionState OlmRatchet OlmActiveRatchet OlmInactiveRatchet OlmChainKey OlmReceivingChain OlmSkippedKey MegolmOutboundState MegolmInboundState MegolmRatchet MegolmSessionKey MegolmExportedKey Curve25519PrivateKey Ed25519PrivateKey AES256Key SecretStorageKey BackupPrivateKey SasSharedSecret AttachmentKey VerifiedKeyExport
'

TABLE_FILE=""
MODULES_DIR=""
PACKAGE_NAME="$(basename "$REPO_ROOT" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g')"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --table) TABLE_FILE="$2"; shift 2 ;;
        --modules-dir) MODULES_DIR="$2"; shift 2 ;;
        --package-name) PACKAGE_NAME="$2"; shift 2 ;;
        *) echo "check-unloggable: unknown argument $1" >&2; exit 64 ;;
    esac
done

if [[ -n "$TABLE_FILE" ]]; then TABLE="$(cat "$TABLE_FILE")"; else TABLE="$DEFAULT_TABLE"; fi
TABLE="$(echo "$TABLE" | sed -E 's/#.*//' | awk 'NF > 0')"
[[ -n "$TABLE" ]] || { echo "check-unloggable: the wrapper table is empty" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fabric-unloggable.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [[ -z "$MODULES_DIR" ]]; then
    cd "$REPO_ROOT" || exit 1
    for module in $(echo "$TABLE" | awk '{print $1}' | sort -u); do
        swift build --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --target "$module" >"$WORK/build.log" 2>&1 || {
            echo "check-unloggable: building $module failed" >&2
            tail -n 5 "$WORK/build.log" >&2
            exit 1
        }
    done
    MODULES_DIR="$(swift build --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --show-bin-path)"
fi

# The compiler runs inside the work folder on relative file names, so every diagnostic starts with the name of the
# file it concerns exactly as written here (`module-FabricCore.swift:4:27: error: ...`).
[[ -d "$MODULES_DIR" ]] && MODULES_DIR="$(cd "$MODULES_DIR" && pwd -P)"
FLAGS=(-typecheck -swift-version 6 -package-name "$PACKAGE_NAME" -I "$MODULES_DIR" -diagnostic-style llvm
    -enable-upcoming-feature ExistentialAny -enable-upcoming-feature InternalImportsByDefault
    -enable-upcoming-feature MemberImportVisibility)

# The control file: logging a String must compile.
cat > "$WORK/control.swift" <<'SWIFT'
import os

func control(_ value: String) {
    Logger(subsystem: "check", category: "control").debug("\(value)")
}
SWIFT

# One file per module (line 2 imports it), one function per wrapper; wrappers.txt holds `<file>:<line> <module>
# <type>` for both lines of each function, so a diagnostic on either line belongs to that wrapper.
: > "$WORK/wrappers.txt"
FILES=()
index=0
while IFS= read -r line; do
    module="$(echo "$line" | awk '{print $1}')"
    file="module-$module.swift"
    printf 'import os\nimport %s\n' "$module" > "$WORK/$file"
    number=2
    for type in $(echo "$line" | cut -d' ' -f2-); do
        index=$((index + 1))
        printf '\nfunc log%d(_ value: %s) {\n    Logger(subsystem: "check", category: "wrapper").debug("\\(value)")\n}\n' \
            "$index" "$type" >> "$WORK/$file"
        echo "$file:$((number + 2)) $module $type" >> "$WORK/wrappers.txt"
        echo "$file:$((number + 3)) $module $type" >> "$WORK/wrappers.txt"
        number=$((number + 4))
    done
    FILES+=("$file")
done <<<"$TABLE"

# typecheck FILE...: one swiftc run over the control and FILE..., its diagnostics in $WORK/out.log.
typecheck() {
    (cd "$WORK" && swiftc "${FLAGS[@]}" control.swift "$@") >"$WORK/out.log" 2>&1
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

# The verdict of each wrapper from the errors on its two lines: unexpected when a line carries an error other than
# the conformance complaint and no line carries the complaint, unloggable when a line carries the complaint,
# compiling when neither line carries an error.
while read -r module type; do
    echo "$MISSING" | grep -qxF "$module" && continue
    errors="$(awk -v m="$module" -v t="$type" '$2 == m && $3 == t {print $1}' "$WORK/wrappers.txt" | while read -r location; do
        errors_at "$location"
    done)"
    if [[ -z "$errors" ]]; then
        echo "check-unloggable: $module.$type compiles inside a logger" >&2
        STATUS=1
    elif echo "$errors" | grep -qF "requires that '$type' conform to"; then
        echo "check-unloggable: $module.$type is unloggable" >&2
    else
        echo "check-unloggable: $module.$type failed for an unexpected reason:" >&2
        echo "$errors" | head -n 3 >&2
        STATUS=1
    fi
done < <(awk '{print $2, $3}' "$WORK/wrappers.txt" | awk '!seen[$0]++')
exit $STATUS
