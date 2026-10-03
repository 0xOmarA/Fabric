#!/usr/bin/env bash
# App-side steps of the bundle assembly (ES 1.12), sourced by scripts/bundle.sh and never run on its own.
#
# Every function takes the bundle path first and fails (returns non-zero after printing a reason to standard
# error) instead of leaving a half-built bundle that looks complete. Nothing here signs: signing and the
# designated-requirement check belong to scripts/bundle.sh alone (backbone 1.4).
#
# Functions read these variables, which scripts/bundle.sh sets before sourcing:
#   REPO_ROOT       repository root
#   IDENTITY_PLIST  the Identity.plist in use
#   IDENTITY_KEY    the entry of its `Bundles` dictionary (release, development, platform)
#   BIN_PATH        SwiftPM build products folder of this assembly

# app_fail MESSAGE: prints why an app-side step failed and returns 1.
app_fail() {
    echo "bundle-app.sh: $*" >&2
    return 1
}

# app_identity_value KEY: one string of the selected `Bundles` entry of Identity.plist, on standard output.
app_identity_value() {
    plutil -extract "Bundles.$IDENTITY_KEY.$1" raw -o - "$IDENTITY_PLIST" 2>/dev/null \
        || app_fail "Identity.plist has no Bundles.$IDENTITY_KEY.$1"
}

# app_shared_value KEY: one top-level string of Identity.plist, on standard output.
app_shared_value() {
    plutil -extract "$1" raw -o - "$IDENTITY_PLIST" 2>/dev/null || app_fail "Identity.plist has no $1"
}

# app_copy_webrtc APP: WebRTC.framework from the build products into Contents/Frameworks (symlinks kept).
app_copy_webrtc() {
    local app="$1" source="$BIN_PATH/WebRTC.framework"
    [[ -d "$source" ]] || app_fail "WebRTC.framework is missing from the build products at $source"  || return 1
    mkdir -p "$app/Contents/Frameworks" || app_fail "cannot create $app/Contents/Frameworks" || return 1
    ditto "$source" "$app/Contents/Frameworks/WebRTC.framework" || app_fail "cannot copy WebRTC.framework"
}

# app_shipped_locales: the language codes of Localization/<lang>.lproj folders, plus `en`, one per line.
app_shipped_locales() {
    local folder
    echo en
    for folder in "$REPO_ROOT"/Localization/*.lproj; do
        [[ -d "$folder" ]] || continue
        folder="${folder##*/}"
        [[ "${folder%.lproj}" == en ]] || echo "${folder%.lproj}"
    done
}

# app_render_info_plist APP: the one Info.plist from Packaging/Info.plist.template and Identity.plist, without
# LSUIElement (the agent role sets `.prohibited` itself, PN 1.2.1), linted.
app_render_info_plist() {
    local app="$1" plist="$1/Contents/Info.plist" identifier name display version build locales locale
    identifier="$(app_identity_value BundleIdentifier)" || return 1
    name="$(app_identity_value BundleName)" || return 1
    display="$(app_identity_value DisplayName)" || return 1
    version="$(app_shared_value ShortVersion)" || return 1
    build="$(app_shared_value BuildNumber)" || return 1
    cp "$REPO_ROOT/Packaging/Info.plist.template" "$plist" || app_fail "cannot copy the Info.plist template" || return 1
    locales="["
    for locale in $(app_shipped_locales); do
        locales="$locales\"$locale\","
    done
    locales="${locales%,}]"
    plutil -replace CFBundleIdentifier -string "$identifier" "$plist" \
        && plutil -replace CFBundleName -string "$name" "$plist" \
        && plutil -replace CFBundleDisplayName -string "$display" "$plist" \
        && plutil -replace CFBundleShortVersionString -string "$version" "$plist" \
        && plutil -replace CFBundleVersion -string "$build" "$plist" \
        && plutil -replace CFBundleURLTypes.1.CFBundleURLSchemes -json "[\"$identifier\"]" "$plist" \
        && plutil -replace CFBundleLocalizations -json "$locales" "$plist" \
        || app_fail "cannot render $plist" || return 1
    if grep -q '@[A-Z_]*@' "$plist"; then
        app_fail "$plist still holds a template placeholder"
        return 1
    fi
    plutil -lint -s "$plist" || app_fail "$plist does not lint"
}

# app_icon APP: Contents/Resources/AppIcon.icns from the checked-in 1024-pixel master (ES 1.12 step 4).
app_icon() {
    local app="$1" master="$REPO_ROOT/Packaging/AppIcon-1024.png" iconset size
    [[ -f "$master" ]] || app_fail "the icon master $master is missing" || return 1
    iconset="$(mktemp -d "${TMPDIR:-/tmp}/fabric-icon.XXXXXX")/AppIcon.iconset" || return 1
    mkdir -p "$iconset" "$app/Contents/Resources" || app_fail "cannot create the icon folders" || return 1
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$master" --out "$iconset/icon_${size}x${size}.png" >/dev/null \
            && sips -z $((size * 2)) $((size * 2)) "$master" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null \
            || app_fail "sips cannot scale the icon to $size" || return 1
    done
    iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns" || app_fail "iconutil failed" || return 1
    rm -rf "${iconset%/*}"
}

# app_localisation APP: Localization/<lang>.lproj folders into Contents/Resources (ES 1.8.13); the base table
# Localization/en.strings becomes en.lproj/Localizable.strings when no en.lproj folder exists.
app_localisation() {
    local app="$1" folder
    mkdir -p "$app/Contents/Resources" || app_fail "cannot create $app/Contents/Resources" || return 1
    for folder in "$REPO_ROOT"/Localization/*.lproj; do
        [[ -d "$folder" ]] || continue
        ditto "$folder" "$app/Contents/Resources/${folder##*/}" || app_fail "cannot copy $folder" || return 1
    done
    if [[ -f "$REPO_ROOT/Localization/en.strings" && ! -d "$REPO_ROOT/Localization/en.lproj" ]]; then
        mkdir -p "$app/Contents/Resources/en.lproj" \
            && cp "$REPO_ROOT/Localization/en.strings" "$app/Contents/Resources/en.lproj/Localizable.strings" \
            || app_fail "cannot copy the base strings" || return 1
    fi
    return 0
}

# app_check_linkage APP: the one executable links WebRTC through @rpath and carries the bundle rpath (ES 1.12
# step 6; backbone F9).
app_check_linkage() {
    local executable="$1/Contents/MacOS/Fabric" libraries commands
    libraries="$(otool -L "$executable")" || app_fail "otool -L failed on $executable" || return 1
    commands="$(otool -l "$executable")" || app_fail "otool -l failed on $executable" || return 1
    [[ "$libraries" == *"@rpath/WebRTC.framework/"* ]] \
        || app_fail "$executable does not link @rpath/WebRTC.framework" || return 1
    [[ "$commands" == *"path @executable_path/../Frameworks "* ]] \
        || app_fail "$executable has no @executable_path/../Frameworks rpath" || return 1
}

# app_check_production_plist APP: a production bundle persists no private log data (ES 1.12 step 8).
app_check_production_plist() {
    if plutil -extract OSLogPreferences raw -o /dev/null "$1/Contents/Info.plist" >/dev/null 2>&1; then
        app_fail "$1 carries OSLogPreferences, which only the audit bundle may have"
        return 1
    fi
    return 0
}

# app_audit_bundle APP AUDIT: a copy of APP at AUDIT with its own bundle identifier (`<id>.audit`) and
# OSLogPreferences that persist debug entries and private data of SUBSYSTEM, for the secrets audit only
# (backbone 7.6). The caller re-renders the launch-agent plist and signs.
app_audit_bundle() {
    local app="$1" audit="$2" subsystem="$3" identifier plist
    plist="$audit/Contents/Info.plist"
    rm -rf "$audit"
    ditto "$app" "$audit" || app_fail "cannot copy $app to $audit" || return 1
    identifier="$(plutil -extract CFBundleIdentifier raw -o - "$plist")" || app_fail "no identifier in $plist" || return 1
    plutil -replace CFBundleIdentifier -string "$identifier.audit" "$plist" \
        && plutil -replace CFBundleDisplayName -string "Fabric Audit" "$plist" \
        && plutil -replace CFBundleURLTypes.1.CFBundleURLSchemes -json "[\"$identifier.audit\"]" "$plist" \
        && plutil -replace OSLogPreferences -json \
            "{\"$subsystem\":{\"DEFAULT-OPTIONS\":{\"Level\":{\"Enable\":\"Debug\",\"Persist\":\"Debug\"},\"Enable-Private-Data\":true}}}" \
            "$plist" \
        || app_fail "cannot render the audit Info.plist" || return 1
    rm -rf "$audit/Contents/Library/LaunchAgents"
    plutil -lint -s "$plist" || app_fail "$plist does not lint"
}
