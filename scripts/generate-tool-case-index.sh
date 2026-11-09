#!/usr/bin/env bash
# Writes the generic tests' generated files from the scenario files and the body files (agent access 17.4, 17.5):
#
# - Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift: every `extension <Name>ToolTests:
#   ToolCaseProvider` or `struct <Name>ToolTests: ToolCaseProvider` in Tools/*ToolTests.swift and
#   Framework/*ToolTests.swift (the production tools' and the fixtures' scenario files), and every type declared
#   `: LeakProbeProvider` in those files, each list sorted by type name. Swift cannot enumerate a protocol's conformers
#   and Fabric takes no macros, so the generic tests join the catalog's descriptors with this index: adding a scenario
#   file adds its cases with no other edit.
# - Tests/FabricSystemTests/AgentAccess/Generic/Generated/<Body>/<Provider><Body>Tests.swift: for every body file
#   Generic/<Body>.swift (a file of Generic/ not named *Tests.swift) and every provider of the index, one
#   `@Suite(.scratchDirectory, .genericCaseSlot)` holding one `@Test(arguments: <Provider>.toolCases, [MCPClientEra.modern, .legacy])`
#   per body function (a `static func <name>(toolCase: ToolCase, era: MCPClientEra` of the body file), which calls
#   `<Body>.<name>(toolCase:era:)`. Swift Testing 6.4's `--filter` matches test IDs without their arguments, so a
#   provider's cases can be admitted alone (scripts/affected.py --admit, scripts/admit-edges.txt) only as functions
#   of their own. The file names `<Provider>.toolCases` symbolically, so it does not change when a provider gains a
#   case, and there is one file per body and provider (never one per provider), so a later body file adds files and
#   re-admits no old case. Each body call builds its own `ProcessRig`, scratch scope and `ServerFarm` tenant, so the
#   suites run side by side without `.serialized`. Each case holds one of the generic cases' slots while it runs
#   (`.genericCaseSlot`, Support/GenericCaseSlots.swift): the tenants share the farm's one tuwunel, and the first full
#   `system` run with all 174 cases free to start at once failed two tests of other suites that pass in every other
#   recent run and hung a third, while `.serialized` inside each suite still let 52 cases run at once (CR-W12-113).
#
# Nobody edits the generated files by hand; `scripts/test.sh` runs this script before building the system tests, and
# lint L38 (AA-L8) fails on each generated file that differs from what it writes, that is missing, or that no body and
# provider asks for any more.
#
# Usage: scripts/generate-tool-case-index.sh [--source DIR] [--check]
#
#   --source DIR   the agent-access system tests' folder (default: Tests/FabricSystemTests/AgentAccess of this
#                  repository); the generated files are written under it, so a test can regenerate a scratch copy
#   --check        write nothing; exit 1 when a generated file differs from what the script writes, is missing or is
#                  stale, printing each such file's path relative to DIR on standard output and a line naming it on
#                  standard error
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SOURCE="$REPO_ROOT/Tests/FabricSystemTests/AgentAccess"
CHECK=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --source) SOURCE="$2"; shift 2 ;;
        --check) CHECK=1; shift ;;
        *) echo "generate-tool-case-index.sh: unknown argument $1" >&2; exit 2 ;;
    esac
done

INDEX_PATH="Support/Generated/ToolCaseIndex.swift"
INDEX="$SOURCE/$INDEX_PATH"
GENERIC="$SOURCE/Generic"
SUITES_PATH="Generic/Generated"
SUITES="$SOURCE/$SUITES_PATH"

# The scenario files' text, in a stable order: Tools/ then Framework/, each sorted by file name.
scenario_text() {
    local folder
    for folder in "$SOURCE/Tools" "$SOURCE/Framework"; do
        [[ -d "$folder" ]] || continue
        find "$folder" -maxdepth 1 -name '*ToolTests.swift' -print0 | LC_ALL=C sort -z | xargs -0 cat 2>/dev/null || true
    done
}

TEXT="$(scenario_text)"
# `extension NameToolTests: ToolCaseProvider` or `struct NameToolTests: ..., ToolCaseProvider`, at the start of a line.
PROVIDERS="$(printf '%s\n' "$TEXT" \
    | sed -nE 's/^[[:space:]]*(extension|struct)[[:space:]]+([A-Za-z_][A-Za-z0-9_]*ToolTests)[[:space:]]*:([^{]*[[:space:],])?[[:space:]]*ToolCaseProvider([[:space:],{].*)?$/\2/p' \
    | LC_ALL=C sort -u)"
# Any `enum`, `struct` or `extension` declared `: LeakProbeProvider` (alone or among other conformances).
PROBES="$(printf '%s\n' "$TEXT" \
    | sed -nE 's/^[[:space:]]*(enum|struct|extension)[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*:([^{]*[[:space:],])?[[:space:]]*LeakProbeProvider([[:space:],{].*)?$/\2/p' \
    | LC_ALL=C sort -u)"

# One sorted list of metatypes named `$1`, typed `$2`, from the names in `$3`.
list() {
    local member="$1" type="$2" names="$3" name
    local entries=()
    while IFS= read -r name; do [[ -n "$name" ]] && entries+=("        $name.self,"); done <<< "$names"
    if [[ ${#entries[@]} -eq 0 ]]; then
        echo "    static let $member: [any $type.Type] = []"
    else
        echo "    static let $member: [any $type.Type] = ["
        printf '%s\n' "${entries[@]}"
        echo "    ]"
    fi
}

generate_index() {
    cat <<'HEADER'
// Generated by scripts/generate-tool-case-index.sh from the scenario files of Tools/ and Framework/.
// Never edit it by hand: add or remove a scenario file and run the script (lint L38, AA-L8, compares the two).

/// The scenario files' declarations the generic tests join with the catalog (agent access 17.4, 17.5), each list
/// sorted by type name.
enum ToolCaseIndex {
    /// The types that register a tool's `ToolCase`.
HEADER
    list providers ToolCaseProvider "$PROVIDERS"
    echo "    /// The types that declare a read model's leak probe."
    list leakProbes LeakProbeProvider "$PROBES"
    echo "}"
}

# The body files of Generic/, one name per line, sorted: every `<Body>.swift` there not named `*Tests.swift`.
body_names() {
    [[ -d "$GENERIC" ]] || return 0
    find "$GENERIC" -maxdepth 1 -type f -name '*.swift' ! -name '*Tests.swift' -print \
        | sed -E 's|^.*/([^/]+)\.swift$|\1|' | LC_ALL=C sort
}

# The body functions of the body file `$1`, in file order: each `static func <name>(` at the start of a line (a doc
# comment's text never is) whose parameters begin `toolCase: ToolCase, era: MCPClientEra`, on its line or the next.
body_functions() {
    /usr/bin/perl -0777 -ne \
        'while (/^[ \t]*static[ \t]+func[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(\s*toolCase:[ \t]*ToolCase[ \t]*,\s*era:[ \t]*MCPClientEra\b/mg) { print "$1\n" }' \
        "$GENERIC/$1.swift"
}

# The generated suite of the body `$1` (whose functions are the lines of `$3`) over the cases of the provider `$2`.
generate_suite() {
    local body="$1" provider="$2" functions="$3" function first=1
    cat <<SUITE
// Generated by scripts/generate-tool-case-index.sh from a body file and a scenario file. Never edit it by hand:
// change either file and run the script (lint L38, AA-L8, compares the two).
// Body file: Generic/$body.swift
// Cases: $provider

import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// One body file's generic tests over one scenario file's cases, in both eras (agent access 17.5):
/// \`$body\` over \`$provider.toolCases\`.
/// Each body arranges, acts and asserts, and builds its own \`ProcessRig\`, scratch scope and \`ServerFarm\` tenant,
/// so the suite runs side by side with every other generated suite, without \`.serialized\`. Each case holds one of
/// the generic cases' slots while it runs (\`.genericCaseSlot\`): the tenants share the farm's one tuwunel, and with
/// every generated case free to start at once the \`system\` run failed tests of other suites (agent access 17.5,
/// CR-W12-113).
@Suite(.scratchDirectory, .genericCaseSlot)
struct $provider${body}Tests {
SUITE
    while IFS= read -r function; do
        [[ -n "$function" ]] || continue
        [[ $first -eq 1 ]] || echo
        first=0
        cat <<TEST
    /// \`$body.$function\` over each case and era.
    @Test(arguments: $provider.toolCases, [MCPClientEra.modern, .legacy])
    func $function(toolCase: ToolCase, era: MCPClientEra) async throws {
        // Arrange
        // Act
        // Assert
        try await $body.$function(toolCase: toolCase, era: era)
    }
TEST
    done <<< "$functions"
    echo "}"
}

# Whether the file `$1` holds exactly the text `$2` and a final newline, as `write_file` writes it.
same_text() {
    [[ -f "$1" ]] && printf '%s\n' "$2" | cmp -s - "$1"
}

# Writes the text `$2` to the file `$1` unless it already holds it, so its modification time, and with it every build
# that compiles it, stays as it was: scripts/test.sh runs this before each build. A changed file is written to a
# temporary file of its own beside it (two runs in one worktree never share one) and moved into place in one step.
TEMPORARY=""
trap 'if [[ -n "$TEMPORARY" ]]; then rm -f "$TEMPORARY"; fi' EXIT
write_file() {
    local file="$1" text="$2"
    same_text "$file" "$text" && return 0
    mkdir -p "$(dirname "$file")"
    TEMPORARY="$(mktemp "$(dirname "$file")/.$(basename "$file" .swift).partial.XXXXXX")"
    printf '%s\n' "$text" > "$TEMPORARY"
    mv "$TEMPORARY" "$file"
    TEMPORARY=""
}

# Every generated suite as `<path relative to SOURCE><TAB><body><TAB><provider>`, one per line, sorted by path.
EXPECTED=""
while IFS= read -r body; do
    [[ -n "$body" ]] || continue
    [[ -n "$(body_functions "$body")" ]] || continue
    while IFS= read -r provider; do
        [[ -n "$provider" ]] || continue
        EXPECTED+="$SUITES_PATH/$body/$provider${body}Tests.swift	$body	$provider"$'\n'
    done <<< "$PROVIDERS"
done <<< "$(body_names)"
EXPECTED="$(printf '%s' "$EXPECTED" | LC_ALL=C sort)"
EXPECTED_PATHS="$(printf '%s\n' "$EXPECTED" | cut -f1)"

# Whether `$1` (relative to SOURCE) is one of the generated suites.
expected_suite() {
    [[ $'\n'"$EXPECTED_PATHS"$'\n' == *$'\n'"$1"$'\n'* ]]
}

# The generated suites on disk, as paths relative to SOURCE, sorted. Only Swift files count: a run's temporary file
# is no suite.
present_suites() {
    [[ -d "$SUITES" ]] || return 0
    (cd "$SOURCE" && find "$SUITES_PATH" -type f -name '*.swift' -print) | LC_ALL=C sort
}

INDEX_TEXT="$(generate_index)"
if [[ $CHECK -eq 1 ]]; then
    stale=()
    if ! same_text "$INDEX" "$INDEX_TEXT"; then
        echo "generate-tool-case-index.sh: ${INDEX#"$REPO_ROOT"/} differs from the scenario files; run scripts/generate-tool-case-index.sh" >&2
        stale+=("$INDEX_PATH")
    fi
    while IFS=$'\t' read -r path body provider; do
        [[ -n "$path" ]] || continue
        if ! same_text "$SOURCE/$path" "$(generate_suite "$body" "$provider" "$(body_functions "$body")")"; then
            echo "generate-tool-case-index.sh: ${SOURCE#"$REPO_ROOT"/}/$path differs from Generic/$body.swift and $provider; run scripts/generate-tool-case-index.sh" >&2
            stale+=("$path")
        fi
    done <<< "$EXPECTED"
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        if ! expected_suite "$path"; then
            echo "generate-tool-case-index.sh: ${SOURCE#"$REPO_ROOT"/}/$path is no suite of a body file and a provider; run scripts/generate-tool-case-index.sh" >&2
            stale+=("$path")
        fi
    done <<< "$(present_suites)"
    if [[ ${#stale[@]} -gt 0 ]]; then
        printf '%s\n' "${stale[@]}" | LC_ALL=C sort
        exit 1
    fi
    exit 0
fi

write_file "$INDEX" "$INDEX_TEXT"
while IFS=$'\t' read -r path body provider; do
    [[ -n "$path" ]] || continue
    write_file "$SOURCE/$path" "$(generate_suite "$body" "$provider" "$(body_functions "$body")")"
done <<< "$EXPECTED"
# A suite no body file and provider asks for any more (a removed scenario file, body file or body function's last
# use) is deleted, and so is a body's folder left empty.
while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    expected_suite "$path" || rm -f "$SOURCE/$path"
done <<< "$(present_suites)"
if [[ -d "$SUITES" ]]; then
    find "$SUITES" -mindepth 1 -type d -empty -delete
fi
