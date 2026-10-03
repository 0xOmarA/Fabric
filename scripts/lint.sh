#!/usr/bin/env bash
# Fabric lint rules L1 to L15 (BB 1.7). Any finding fails the run.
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
# Written for bash 3.2 (the macOS system shell): no associative arrays, no mapfile.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
RULES="L1,L2,L3,L4,L5,L6,L7,L8,L9,L10,L11,L12,L13,L14,L15"
SWIFTPM_CACHE="${FABRIC_SWIFTPM_CACHE:-$SCRIPT_DIR/../.tools/swiftpm-cache}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) ROOT="$(cd "$2" && pwd -P)"; shift 2 ;;
        --rules) RULES="$2"; shift 2 ;;
        *) echo "lint: unknown argument $1" >&2; exit 64 ;;
    esac
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fabric-lint.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FINDINGS=0
# Shell glob of file names that grep_sources skips; set around one call by rules with a file-level exception.
GREP_SKIP_NAME='\0'

# finding RULE PATH LINE MESSAGE: prints one finding and counts it.
finding() {
    FINDINGS=$((FINDINGS + 1))
    echo "$1 ${2#$ROOT/}:$3: $4"
}

wants() { case ",$RULES," in *",$1,"*) return 0 ;; *) return 1 ;; esac }

# Swift files below a folder of the checked root, fixtures excluded.
swift_files() {
    [[ -d "$ROOT/$1" ]] || return 0
    find "$ROOT/$1" -name '*.swift' -not -path '*/Fixtures/*' | LC_ALL=C sort
}

# code_of FILE: the file without comments, line numbers preserved, string literals kept.
code_of() {
    local out="$WORK/code/${1#$ROOT/}"
    if [[ ! -f "$out" ]]; then
        mkdir -p "$(dirname "$out")"
        awk '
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
        }' "$1" > "$out"
    fi
    echo "$out"
}

# nostr_of FILE: code_of with the contents of string literals blanked, so words inside strings never match.
nostr_of() {
    local out="$WORK/nostr/${1#$ROOT/}"
    if [[ ! -f "$out" ]]; then
        mkdir -p "$(dirname "$out")"
        sed -E 's/"([^"\\]|\\.)*"/""/g' "$(code_of "$1")" > "$out"
    fi
    echo "$out"
}

# target_of FILE: the target folder name of a file below Sources/.
target_of() { local rel="${1#$ROOT/Sources/}"; echo "${rel%%/*}"; }

# in_allowlist FILE LISTFILE: whether the repository-relative path of FILE is listed.
in_allowlist() {
    local rel="${1#$ROOT/}" list="$ROOT/scripts/$2" entry
    [[ -f "$list" ]] || return 1
    while IFS= read -r entry; do
        entry="${entry%%#*}"
        entry="$(echo "$entry" | awk '{$1 = $1; print}')"
        [[ -z "$entry" ]] && continue
        case "$entry" in
            */) [[ "$rel" == "$entry"* ]] && return 0 ;;
            *) [[ "$rel" == "$entry" ]] && return 0 ;;
        esac
    done < "$list"
    return 1
}

# grep_rule RULE REGEX MESSAGE [ALLOW...]: findings for REGEX in the code of every Sources file whose target
# is not named in ALLOW (exact target names).
grep_sources() {
    local rule="$1" regex="$2" message="$3"; shift 3
    local file target skip allowed hit
    for file in $(swift_files Sources); do
        case "$(basename "$file")" in $GREP_SKIP_NAME) continue ;; esac
        target="$(target_of "$file")"
        skip=0
        for allowed in "$@"; do [[ "$target" == "$allowed" ]] && skip=1; done
        [[ $skip -eq 1 ]] && continue
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding "$rule" "$file" "${hit%%:*}" "$message"
        done < <(grep -nE -- "$regex" "$(nostr_of "$file")" || true)
    done
}

# Frameworks BB 1.1 allows a target to import besides its direct dependencies (Foundation everywhere but the
# dispatching executable).
frameworks_of() {
    case "$1" in
        Fabric) echo "" ;;
        FabricSQLite) echo "Foundation SQLite3 Dispatch" ;;
        FabricCore) echo "Foundation os Synchronization" ;;
        FabricCrypto) echo "Foundation CryptoKit CommonCrypto" ;;
        FabricStore) echo "Foundation CryptoKit" ;;
        FabricTestHarness) echo "Foundation Network" ;;
        FabricNet) echo "Foundation Network CryptoKit" ;;
        FabricAccount) echo "Foundation Security" ;;
        FabricMedia) echo "Foundation ImageIO AVFoundation UniformTypeIdentifiers CoreGraphics CoreVideo CryptoKit" ;;
        FabricTextLayout) echo "Foundation CoreText CoreGraphics" ;;
        FabricCallMedia) echo "Foundation AVFoundation CoreMedia CoreVideo ScreenCaptureKit" ;;
        FabricPlatform) echo "Foundation AppKit CoreGraphics UserNotifications ServiceManagement OSLog Network" ;;
        FabricPresentation) echo "Foundation Observation" ;;
        FabricUI) echo "Foundation AppKit SwiftUI QuartzCore AVKit QuickLookUI AuthenticationServices CoreImage" ;;
        FabricAgentRole) echo "Foundation AppKit" ;;
        FabricAppRole) echo "Foundation AppKit" ;;
        FabricPlatformProbe) echo "Foundation AppKit" ;;
        *) echo "Foundation" ;;
    esac
}

rule_L1() {
    [[ -d "$ROOT/Sources" ]] || return 0
    local pkg dir target allowed file module line
    pkg="$(swift package --package-path "$ROOT" --cache-path "$SWIFTPM_CACHE" dump-package 2>"$WORK/dump.err")" || {
        finding L1 "$ROOT/Package.swift" 1 "swift package dump-package failed: $(head -c 300 "$WORK/dump.err")"
        return 0
    }
    for dir in "$ROOT"/Sources/*/; do
        target="$(basename "$dir")"
        allowed=" $(jq -r --arg t "$target" '.targets[] | select(.name == $t) | .dependencies[] | (.byName // .target // .product)[0]' <<<"$pkg" | tr '\n' ' ') $target $(frameworks_of "$target") Swift _Concurrency "
        for file in $(swift_files "Sources/$target"); do
            while IFS= read -r line; do
                [[ -z "$line" ]] && continue
                module="$(echo "${line#*:}" | sed -E 's/^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((struct|class|enum|protocol|typealias|func|var|let)[[:space:]]+)?([A-Za-z0-9_]+).*/\7/')"
                case "$allowed" in
                    *" $module "*) ;;
                    *) finding L1 "$file" "${line%%:*}" "$target imports $module, which is neither a direct dependency nor an allowed framework" ;;
                esac
                case "$target:$module" in
                    FabricTestHarness:Testing | FabricTestDoubles:Testing)
                        finding L1 "$file" "${line%%:*}" "test-support target $target imports Testing" ;;
                esac
            done < <(grep -nE '^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+[A-Za-z]' "$(code_of "$file")" || true)
        done
    done
}

ISLAND_FILES="
Sources/FabricSQLite/
Sources/FabricStore/Isolation/StoreExecutors.swift
Sources/FabricCrypto/Primitives/CommonCryptoShim.swift
Sources/FabricCrypto/Primitives/SharedSecretBytes.swift
Sources/FabricAccount/Keychain/KeychainCalls.swift
Sources/FabricAccount/Platform/HostIdentity.swift
Sources/FabricTextLayout/CoreTextBridge.swift
Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift
"

rule_L2() {
    local file rel island ok hit
    for file in $(swift_files Sources); do
        rel="${file#$ROOT/}"
        ok=0
        for island in $ISLAND_FILES; do
            case "$island" in */) [[ "$rel" == "$island"* ]] && ok=1 ;; *) [[ "$rel" == "$island" ]] && ok=1 ;; esac
        done
        [[ $ok -eq 1 ]] && continue
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding L2 "$file" "${hit%%:*}" "the unsafe keyword outside the island files of BB 1.6"
        done < <(grep -nE '(^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)' "$(nostr_of "$file")" | grep -vE 'unsafeFlags' || true)
    done
}

rule_L3() {
    local file
    for file in $(swift_files Sources); do
        case "$file" in */Repositories/* | */Credentials/* | */Capabilities/* | */CryptoState/*) ;; *) continue ;; esac
        awk -v rule=L3 -v file="$file" -v root="$ROOT/" '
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
        }' "$(code_of "$file")" > "$WORK/l3.out"
        while IFS= read -r line; do [[ -n "$line" ]] && { FINDINGS=$((FINDINGS + 1)); echo "$line"; }; done < "$WORK/l3.out"
    done
}

rule_L4() {
    grep_sources L4 '(^|[^A-Za-z0-9_.])(print|debugPrint|NSLog|os_log)\(' "forbidden logging call, use os.Logger through Log (BB 7)"
    GREP_SKIP_NAME='LogExport*.swift'
    grep_sources L4 '(^|[^A-Za-z0-9_])Date\(\)|(^|[^A-Za-z0-9_])Date\.now' "wall-clock Date outside FabricPresentation, FabricUI and log export (Law 14)" FabricPresentation FabricUI
    GREP_SKIP_NAME='\0'
    grep_sources L4 'localizedLowercase|lowercased\(with:|uppercased\(with:|capitalized\(with:|NumberFormatter|DateFormatter|Locale\.current|String\(format:' "locale-sensitive API outside FabricPresentation and FabricUI (Law 24)" FabricPresentation FabricUI
    grep_sources L4 'URLSession' "URLSession outside FabricNet and FabricTestHarness (Law 13)" FabricNet FabricTestHarness
}

rule_L5() {
    local file hit
    for file in $(swift_files Sources); do
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            in_allowlist "$file" reveal-allowlist.txt || finding L5 "$file" "${hit%%:*}" "reveal or withSecretBytes call outside scripts/reveal-allowlist.txt (BB 7.3)"
        done < <(grep -nE '(^|[^A-Za-z0-9_])(reveal[A-Za-z]*|withSecretBytes)[[:space:]]*(\(|\{)' "$(nostr_of "$file")" | grep -vE 'func[[:space:]]+(reveal[A-Za-z]*|withSecretBytes)' || true)
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            in_allowlist "$file" consent-allowlist.txt || finding L5 "$file" "${hit%%:*}" "DestructiveConsent constructed outside scripts/consent-allowlist.txt (BB 5.4)"
        done < <(grep -nE 'DestructiveConsent\(' "$(nostr_of "$file")" || true)
    done
}

rule_L6() {
    [[ -d "$ROOT/Sources" ]] || return 0
    local out written graphs
    out="$(swift package --package-path "$ROOT" --cache-path "$SWIFTPM_CACHE" dump-symbol-graph --minimum-access-level private --skip-synthesized-members 2>&1)" || {
        finding L6 "$ROOT/Package.swift" 1 "swift package dump-symbol-graph failed: $(echo "$out" | tail -n 3 | head -c 400)"
        return 0
    }
    written="$(echo "$out" | sed -n 's/^Files written to //p' | tail -n 1)"
    [[ -d "$written" ]] || { finding L6 "$ROOT/Package.swift" 1 "dump-symbol-graph wrote no symbol graph"; return 0; }
    cat > "$WORK/l6.jq" <<'JQ'
def key($path; $uri; $pos): ($path | join(".")) + "|" + $uri + "|" + ($pos.line | tostring) + ":" + ($pos.character | tostring);
.symbols as $all
| ($all | map(select(.location != null) | {key: key(.pathComponents; .location.uri; .location.position), value: true}) | from_entries) as $at
| $all[]
| select(.location != null and (.location.uri | startswith($prefix)) and .docComment == null)
| select((.kind.identifier == "swift.init" and ($at[key(.pathComponents[:-1]; .location.uri; .location.position)] // false)) | not)
| "\(.location.uri | ltrimstr("file://"))\t\(.location.position.line + 1)\t\(.pathComponents | join("."))"
JQ
    local file line text
    for graphs in "$written"/*.symbols.json; do
        [[ -f "$graphs" ]] || continue
        while IFS=$'\t' read -r file line text; do
            [[ -z "$file" ]] && continue
            finding L6 "$file" "$line" "$text has no doc comment"
        done < <(jq -r --arg prefix "file://$ROOT/Sources/" -f "$WORK/l6.jq" "$graphs")
    done
}

rule_L7() {
    local file
    for file in $(swift_files Sources); do
        awk -v rule=L7 -v file="$file" -v root="$ROOT/" -v allow="$ROOT/scripts/concurrent-allowlist.txt" '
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
        }' "$(code_of "$file")" > "$WORK/l7.out"
        while IFS= read -r line; do [[ -n "$line" ]] && { FINDINGS=$((FINDINGS + 1)); echo "$line"; }; done < "$WORK/l7.out"
    done
}

rule_L8() {
    local file hit
    for file in $(swift_files Sources); do
        in_allowlist "$file" task-roots.txt && continue
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding L8 "$file" "${hit%%:*}" "Task root outside scripts/task-roots.txt (BB 6.4)"
        done < <(grep -nE '(^|[^A-Za-z0-9_.])Task(<[^>{]*>)?(\([^)]*\))?[[:space:]]*\{|Task\.detached' "$(nostr_of "$file")" || true)
    done
}

rule_L9() {
    local file
    for file in $(swift_files Tests); do
        awk -v rule=L9 -v file="$file" -v root="$ROOT/" '
        function stripped(s,    out, i, c, instr) {
            out = ""; instr = 0
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (instr) { if (c == "\\") { i++; continue } if (c == "\"") instr = 0; continue }
                if (c == "\"") { instr = 1; continue }
                out = out c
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
            line = $0
            if (state == 0) {
                if (line ~ /^[ \t]*@Test([ \t(]|$)/) { state = 1; testLine = NR }
                else next
            }
            if (state == 1) {
                if (line ~ /func[ \t]+[A-Za-z_]/) {
                    testName = line; sub(/^.*func[ \t]+/, "", testName); sub(/[^A-Za-z0-9_].*$/, "", testName)
                    if (testName ~ /^test/) fail("test name " testName " starts with test")
                    state = 2; depth = 0; opened = 0; ncomments = 0
                } else { next }
            }
            if (state == 2) {
                code = stripped(line)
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
        }' "$file" > "$WORK/l9.out"
        while IFS= read -r line; do [[ -n "$line" ]] && { FINDINGS=$((FINDINGS + 1)); echo "$line"; }; done < "$WORK/l9.out"
    done
}

rule_L10() {
    local hit config out
    grep_sources L10 '@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)|DispatchQueue\.main\.sync|(^|[^A-Za-z0-9_])fatalError\(|(^|[^A-Za-z0-9_])precondition(Failure)?\(' "crash or isolation escape (BB 0.2)"
    [[ -d "$ROOT/Sources" ]] || return 0
    config="$(swift format dump-configuration | jq -c '{version: 1, rules: (.rules | map_values(false) | .NeverForceUnwrap = true | .NeverUseForceTry = true | .NeverUseImplicitlyUnwrappedOptionals = true)}')"
    out="$(swift format lint --strict --recursive --configuration "$config" "$ROOT/Sources" 2>&1 || true)"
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
    done <<<"$out"
}

rule_L11() {
    local file hit has_sql=0
    for file in $(swift_files Sources); do
        hit="$(grep -cE '(^|[^A-Za-z0-9_])sql:[[:space:]]*"' "$(code_of "$file")" || true)"
        [[ "${hit:-0}" -gt 0 ]] && has_sql=1
    done
    [[ $has_sql -eq 0 ]] && return 0
    if ! find "$ROOT/Tests" -name 'StatementPlanTests.swift' -not -path '*/Fixtures/*' 2>/dev/null | grep -q .; then
        finding L11 "$ROOT/Tests" 1 "sql: literals exist but no StatementPlanTests.swift prepares them (DC 2.2)"
    fi
    if [[ ! -s "$ROOT/scripts/large-tables.txt" ]] || ! grep -qvE '^[[:space:]]*(#|$)' "$ROOT/scripts/large-tables.txt"; then
        finding L11 "$ROOT/scripts/large-tables.txt" 1 "sql: literals exist but scripts/large-tables.txt lists no table"
    fi
}

rule_L12() {
    local file hit
    for file in $(swift_files Sources); do
        in_allowlist "$file" read-evidence-allowlist.txt && continue
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding L12 "$file" "${hit%%:*}" "ReadEvidence initialiser outside scripts/read-evidence-allowlist.txt (PN 1.11.3)"
        done < <(grep -nE '(^|[^A-Za-z0-9_])ReadEvidence\(' "$(nostr_of "$file")" || true)
    done
}

rule_L13() {
    local file hit declares=0
    for file in $(swift_files Sources); do
        grep -qE '(^|[^A-Za-z0-9_])mayPark([^A-Za-z0-9_]|$)' "$(code_of "$file")" && declares=1
    done
    [[ $declares -eq 0 ]] && return 0
    for file in $(swift_files Tests/FabricRuntimeTests); do
        grep -qE 'mayPark' "$(code_of "$file")" && grep -qE 'automatic' "$(code_of "$file")" && return 0
    done
    finding L13 "$ROOT/Tests/FabricRuntimeTests" 1 "userParking .mayPark exists but FabricRuntimeTests has no registration check against LaneClass.automatic (BB 4.3)"
}

rule_L14() {
    local file hit
    for file in $(swift_files Sources); do
        case "$file" in */MediaLocator.swift) ;; *)
            while IFS= read -r hit; do
                [[ -z "$hit" ]] && continue
                finding L14 "$file" "${hit%%:*}" "_matrix/media outside MediaLocator.swift (ES1)"
            done < <(grep -nF '_matrix/media' "$(code_of "$file")" || true) ;;
        esac
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding L14 "$file" "${hit%%:*}" "access_token= in a URL (ES2)"
        done < <(grep -nF 'access_token=' "$(code_of "$file")" || true)
        while IFS= read -r hit; do
            [[ -z "$hit" ]] && continue
            finding L14 "$file" "${hit%%:*}" "WebKit is not used (ES3)"
        done < <(grep -nE '(^|[^A-Za-z0-9_])(WebKit|WKWebView)([^A-Za-z0-9_]|$)' "$(code_of "$file")" || true)
    done
    for file in $(swift_files Sources/FabricUI); do
        grep -qE 'import[[:space:]]+SwiftUI' "$(code_of "$file")" || continue
        awk -v rule=L14 -v file="$file" -v root="$ROOT/" '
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
        }' "$(code_of "$file")" > "$WORK/l14.out"
        while IFS= read -r hit; do [[ -n "$hit" ]] && { FINDINGS=$((FINDINGS + 1)); echo "$hit"; }; done < "$WORK/l14.out"
    done
}

rule_L15() {
    local dir="$ROOT/Sources/Fabric" template="$ROOT/scripts/templates/main.swift" entries
    [[ -d "$dir" ]] || { finding L15 "$dir" 1 "Sources/Fabric does not exist"; return 0; }
    entries="$(cd "$dir" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ')"
    [[ "$entries" == "./main.swift " ]] || finding L15 "$dir" 1 "Sources/Fabric must contain exactly main.swift, found: $entries"
    if [[ ! -f "$template" ]]; then
        finding L15 "$template" 1 "the dispatch template is missing"
    elif [[ ! -f "$dir/main.swift" ]] || ! cmp -s "$template" "$dir/main.swift"; then
        finding L15 "$dir/main.swift" 1 "differs from scripts/templates/main.swift (BB G8, 1.4.1)"
    fi
}

for rule in L1 L2 L3 L4 L5 L6 L7 L8 L9 L10 L11 L12 L13 L14 L15; do
    wants "$rule" && "rule_$rule"
done

if [[ $FINDINGS -gt 0 ]]; then
    echo "lint: $FINDINGS finding(s)" >&2
    exit 1
fi
echo "lint: clean" >&2
