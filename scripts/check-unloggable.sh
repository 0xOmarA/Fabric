#!/usr/bin/env bash
# Passes only if every secret and user-text wrapper fails to compile when logged (BB 7.3, 7.6, F14).
#
# For each wrapper type the script type-checks a snippet that interpolates a value of the type into an
# os.Logger call. The snippet must fail, and fail for the reason F14 records: the compiler's complaint that
# the type "requires" a CustomStringConvertible conformance it does not have. A snippet that fails for any
# other reason (a missing module, a missing type) fails the check too, because it would prove nothing. A
# control snippet that logs a String must compile, which proves the toolchain flags work.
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

FLAGS=(-typecheck -swift-version 6 -package-name "$PACKAGE_NAME" -I "$MODULES_DIR"
    -enable-upcoming-feature ExistentialAny -enable-upcoming-feature InternalImportsByDefault
    -enable-upcoming-feature MemberImportVisibility)

cat > "$WORK/control.swift" <<'SWIFT'
import os

func control(_ value: String) {
    Logger(subsystem: "check", category: "control").debug("\(value)")
}
SWIFT
swiftc "${FLAGS[@]}" "$WORK/control.swift" >"$WORK/control.log" 2>&1 || {
    echo "check-unloggable: the control snippet does not compile, so the check proves nothing" >&2
    head -n 5 "$WORK/control.log" >&2
    exit 1
}

STATUS=0
while IFS= read -r line; do
    module="$(echo "$line" | awk '{print $1}')"
    for type in $(echo "$line" | cut -d' ' -f2-); do
        snippet="$WORK/$module-$type.swift"
        cat > "$snippet" <<SWIFT
import os
import $module

func log(_ value: $type) {
    Logger(subsystem: "check", category: "wrapper").debug("\\(value)")
}
SWIFT
        if swiftc "${FLAGS[@]}" "$snippet" >"$WORK/out.log" 2>&1; then
            echo "check-unloggable: $module.$type compiles inside a logger" >&2
            STATUS=1
        elif grep -q "requires that '$type' conform to" "$WORK/out.log"; then
            echo "check-unloggable: $module.$type is unloggable" >&2
        else
            echo "check-unloggable: $module.$type failed for an unexpected reason:" >&2
            head -n 3 "$WORK/out.log" >&2
            STATUS=1
        fi
    done
done <<<"$TABLE"
exit $STATUS
