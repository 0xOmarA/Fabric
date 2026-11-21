# The record of one whole-package test build (`swift build --build-tests`) and its optional gui-suite bundle,
# made by scripts/prebuild.sh and trusted by `scripts/test.sh --prebuilt`, so the suites of one check build nothing
# again: the lead's check built the whole package and then each suite built its own targets once more (unit made 34
# `swift build` calls, 129 to 194 s) and assembled the bundle again (system and gui, 76 to 162 s each), measured over
# four checks on 2026-11-16.
#
# The record is the file <scratch>/prebuilt/record:
#   tree <the tree of HEAD the build was made from>
#   build-database <modification time, size and inode of the build system's database after the build>
#   gui-bundle <the bundle's path> (only with --with-bundle)
# It holds only when, at the time it is read, the working tree is clean (no change and no untracked file that git does
# not ignore), HEAD's tree is the one recorded, and the build database is the one recorded. Every `swift build` in that
# folder that does any work writes the database, so a build made since (of another commit, or of the same one with
# other files) breaks the record; a commit checked out since, or a file changed, breaks it too. A record that does not
# hold is never repaired: the run builds as it would without one.
#
# Usage (sourced; needs REPO_ROOT):
#   prebuilt_folder SCRATCH            prints <scratch>/prebuilt (SCRATCH absolute, or empty for the default .build)
#   prebuilt_tree                      prints HEAD's tree when the working tree is clean, else fails saying why
#   prebuilt_database SCRATCH          prints the build database's line, or fails when the folder holds none
#   prebuilt_holds SCRATCH             succeeds when the build record holds, printing the path if it has a bundle

prebuilt_folder() {
    local scratch="${1:-$REPO_ROOT/.build}"
    echo "$scratch/prebuilt"
}

prebuilt_tree() {
    local changes
    changes="$(git -C "$REPO_ROOT" status --porcelain --untracked-files=all 2>/dev/null)" || { echo "git status failed"; return 1; }
    if [[ -n "$changes" ]]; then
        echo "the working tree differs from HEAD ($(printf '%s\n' "$changes" | head -3 | tr '\n' ' ')...)"
        return 1
    fi
    git -C "$REPO_ROOT" rev-parse 'HEAD^{tree}' 2>/dev/null || { echo "no HEAD"; return 1; }
}

# The build system's own database: swift-build's (out/Intermediates.noindex/XCBuildData/build.db) or the native build
# system's (build.db at the folder's top).
prebuilt_database() {
    local scratch="${1:-$REPO_ROOT/.build}" file
    for file in "$scratch/out/Intermediates.noindex/XCBuildData/build.db" "$scratch/build.db"; do
        [[ -f "$file" ]] || continue
        /usr/bin/stat -f '%Fm %z %i' "$file" || return 1
        return 0
    done
    echo "no build database in $scratch"
    return 1
}

prebuilt_holds() {
    local scratch="${1:-$REPO_ROOT/.build}" folder record tree database recorded_tree recorded_database bundle="" key value
    folder="$(prebuilt_folder "$scratch")"
    record="$folder/record"
    [[ -f "$record" ]] || { echo "no record of a whole-package build in $folder"; return 1; }
    while read -r key value; do
        case "$key" in
            tree) recorded_tree="$value" ;;
            build-database) recorded_database="$value" ;;
            gui-bundle)
                [[ -n "$value" && -d "$value" ]] || { echo "the recorded gui bundle ${value:-(none)} is missing"; return 1; }
                bundle="$value" ;;
        esac
    done <"$record"
    tree="$(prebuilt_tree)" || { echo "$tree"; return 1; }
    [[ "$tree" == "${recorded_tree:-}" ]] || { echo "HEAD's tree is $tree, the build was made from ${recorded_tree:-none}"; return 1; }
    database="$(prebuilt_database "$scratch")" || { echo "$database"; return 1; }
    [[ "$database" == "${recorded_database:-}" ]] \
        || { echo "the build database changed since the recorded build (a build ran in this folder since)"; return 1; }
    printf '%s' "$bundle"
}
