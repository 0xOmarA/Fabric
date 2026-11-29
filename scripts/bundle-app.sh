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
# LSUIElement (the agent role sets `.prohibited` itself, PN 1.2.1; only a gui test copy adds it,
# `app_mark_suite_accessory`), linted.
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
        && plutil -replace NSServices.0.NSMenuItem.default -string "Open in $display" "$plist" \
        && plutil -replace NSServices.0.NSPortName -string "$name" "$plist" \
        && plutil -replace CFBundleLocalizations -json "$locales" "$plist" \
        || app_fail "cannot render $plist" || return 1
    if grep -q '@[A-Z_]*@' "$plist"; then
        app_fail "$plist still holds a template placeholder"
        return 1
    fi
    plutil -lint -s "$plist" || app_fail "$plist does not lint"
}

# The Info.plist keys through which LaunchServices chooses an app for a link or a file, or offers it a selection: URL
# schemes, document types, the type declarations those name, and Services (Open in Fabric, which also takes text and
# links dropped on the Dock icon).
APP_CLAIM_KEYS=(CFBundleURLTypes CFBundleDocumentTypes UTExportedTypeDeclarations UTImportedTypeDeclarations NSServices)

# app_plist_has KEY PLIST: whether PLIST has a top-level KEY of any type.
app_plist_has() {
    plutil -extract "$1" xml1 -o /dev/null "$2" >/dev/null 2>&1
}

# app_strip_suite_claims APP: a test copy claims no URL scheme, not even its sign-in callback, no document type and no
# Service, so LaunchServices never picks one for a `matrix:` link, a sign-in callback or a file the owner opens, and the
# owner's Services menu never lists one. A test that needs a
# copy to receive a link hands it to that copy directly (`NSWorkspace.open(_:withApplicationAt:configuration:)`); a test
# copy's sign-in callback never leaves its process (the loopback browser).
app_strip_suite_claims() {
    local plist="$1/Contents/Info.plist" key
    for key in "${APP_CLAIM_KEYS[@]}"; do
        if app_plist_has "$key" "$plist"; then
            plutil -remove "$key" "$plist" || app_fail "cannot remove $key from $plist" || return 1
        fi
    done
}

# app_mark_suite_accessory APP: a gui test copy's Info.plist declares LSUIElement, so the copy checks in with the window
# server as an accessory application and macOS never brings it forward when it is launched: LaunchServices decides that
# at check-in, before the app's first statement runs, and with a sibling test copy in front it brought every launch
# forward despite NSWorkspace's `activates = false` (row D12, 2026-11-23: a copy that took the front got another tool's
# Escape). The copy makes itself a regular application at once as the real app does (`InstanceGate`), so its Dock tile,
# menu bar and a deliberate raise are as before; the real app's Info.plist carries no LSUIElement.
app_mark_suite_accessory() {
    plutil -replace LSUIElement -bool true "$1/Contents/Info.plist" || app_fail "cannot write LSUIElement to $1" || return 1
}

# app_check_suite_claims APP: a bundle that carries `FabricTestSuite` holds none of APP_CLAIM_KEYS; the real app is not
# checked here (preview/check.py checks its two schemes).
app_check_suite_claims() {
    local plist="$1/Contents/Info.plist" key
    app_plist_has FabricTestSuite "$plist" || return 0
    for key in "${APP_CLAIM_KEYS[@]}"; do
        if app_plist_has "$key" "$plist"; then
            app_fail "$1 is a test copy but its Info.plist carries $key, so LaunchServices could choose it for a link or a file, or list its Service"
            return 1
        fi
    done
}

# app_package_deployment_target: the macOS deployment target of Package.swift (`.macOS(.v26)` gives 26.0), on
# standard output, so the asset catalog is compiled for the same system the executable is built for.
app_package_deployment_target() {
    local major
    major="$(sed -n 's/.*platforms: *\[ *\.macOS(\.v\([0-9][0-9]*\)).*/\1/p' "$REPO_ROOT/Package.swift" | head -n 1)"
    [[ -n "$major" ]] || app_fail "Package.swift names no .macOS(.vNN) platform" || return 1
    echo "$major.0"
}

# app_icon APP: the app's one asset catalogue, compiled by Xcode's actool for macOS (ES 1.12 step 4, E15): the Icon
# Composer document Packaging/AppIcon.icon, Packaging/Assets.xcassets (AccentColor, DESIGN.md 2.6.7's four accent
# values) and FabricUI's Sources/FabricUI/Design/Symbols.xcassets (2.8's custom symbols, which FabricUI's
# SymbolCatalogue finds in the main bundle; CR-W14-55) into Contents/Resources/Assets.car, with the AppIcon stacks of
# every appearance (default, dark, tinted); the static Contents/Resources/AppIcon.icns fallback with every size from 16
# to 1024 pixels for anything that reads only CFBundleIconFile; and CFBundleIconName, CFBundleIconFile (both AppIcon)
# and NSAccentColorName (AccentColor) from actool's partial Info.plist. An actool error or warning, a catalogue
# without the accent or one of the custom symbols, an AppIcon without its light or dark stack (`app_icon_stacks`), or an
# AppIcon.icns without one of the sizes from 16 to 1024 pixels (`app_icon_sizes`), fails the step.
app_icon() {
    local app="$1" document="$REPO_ROOT/Packaging/AppIcon.icon" resources="$1/Contents/Resources" plist="$1/Contents/Info.plist"
    local assets="$REPO_ROOT/Packaging/Assets.xcassets" symbols="$REPO_ROOT/Sources/FabricUI/Design/Symbols.xcassets"
    local actool target work partial key value expected listing name stacks sizes size
    [[ -f "$document/icon.json" ]] || app_fail "the icon document $document is missing" || return 1
    [[ -f "$assets/AccentColor.colorset/Contents.json" ]] || app_fail "the accent colour $assets/AccentColor.colorset is missing" || return 1
    [[ -f "$symbols/Contents.json" ]] || app_fail "the symbol catalogue $symbols is missing" || return 1
    actool="$(xcrun --find actool 2>/dev/null)" \
        || app_fail "Xcode's actool is missing (xcrun --find actool); the bundle needs Xcode to compile its icon (E15)" || return 1
    target="$(app_package_deployment_target)" || return 1
    mkdir -p "$resources" || app_fail "cannot create $resources" || return 1
    work="$(mktemp -d "${TMPDIR:-/tmp}/fabric-icon.XXXXXX")" || app_fail "cannot create the icon work folder" || return 1
    partial="$work/AppIcon-partial.plist"
    if ! "$actool" "$document" "$assets" "$symbols" --compile "$resources" --platform macosx --minimum-deployment-target "$target" \
        --app-icon AppIcon --accent-color AccentColor --standalone-icon-behavior all --output-partial-info-plist "$partial" \
        --output-format human-readable-text --errors --warnings >"$work/actool.log" 2>&1; then
        cat "$work/actool.log" >&2
        rm -rf "$work"
        app_fail "actool could not compile $document, $assets and $symbols"
        return 1
    fi
    if grep -q -i -E '(error|warning):' "$work/actool.log"; then
        cat "$work/actool.log" >&2
        rm -rf "$work"
        app_fail "actool reported problems with $document, $assets or $symbols"
        return 1
    fi
    for key in CFBundleIconName CFBundleIconFile NSAccentColorName; do
        expected=AppIcon
        [[ "$key" == NSAccentColorName ]] && expected=AccentColor
        value="$(plutil -extract "$key" raw -o - "$partial" 2>/dev/null)" \
            || { rm -rf "$work"; app_fail "actool's partial Info.plist has no $key"; return 1; }
        [[ "$value" == "$expected" ]] || { rm -rf "$work"; app_fail "actool named $value for $key, not $expected"; return 1; }
        plutil -replace "$key" -string "$value" "$plist" || { rm -rf "$work"; app_fail "cannot write $key"; return 1; }
    done
    rm -rf "$work"
    [[ -s "$resources/Assets.car" && -s "$resources/AppIcon.icns" ]] \
        || app_fail "actool wrote no Assets.car or AppIcon.icns into $resources" || return 1
    listing="$(xcrun assetutil --info "$resources/Assets.car" 2>/dev/null)" || app_fail "assetutil cannot read $resources/Assets.car" || return 1
    for name in AccentColor "$symbols"/*.symbolset; do
        name="${name##*/}"
        name="${name%.symbolset}"
        [[ "$listing" == *"\"Name\" : \"$name\""* ]] || app_fail "$resources/Assets.car has no $name" || return 1
    done
    stacks="$(app_icon_stacks "$listing")"
    for name in NSAppearanceNameAqua NSAppearanceNameDarkAqua; do
        grep -q -x "$name" <<<"$stacks" || app_fail "$resources/Assets.car has no AppIcon stack for $name" || return 1
    done
    sizes="$(app_icon_sizes "$resources/AppIcon.icns")" || app_fail "iconutil cannot read $resources/AppIcon.icns" || return 1
    for size in 16 32 64 128 256 512 1024; do
        grep -q -x "$size" <<<"$sizes" || app_fail "$resources/AppIcon.icns has no image of $size pixels" || return 1
    done
}

# app_icon_stacks LISTING: the appearances of AppIcon's icon image stacks in LISTING, the text `assetutil --info` prints
# for a compiled catalogue, one a line (NSAppearanceNameAqua for the light stack, NSAppearanceNameDarkAqua for the
# dark). An entry is the text between a line "  {" and a line "  }"; its own keys are indented four spaces, so a layer's
# name inside the stack is not the stack's.
app_icon_stacks() {
    printf '%s\n' "$1" | awk '
        /^  \{/ { entry = "" }
        { entry = entry $0 "\n" }
        /^  \}/ {
            if (entry ~ /\n    "AssetType" : "IconImageStack",?\n/ && entry ~ /\n    "Name" : "AppIcon",?\n/ && match(entry, /\n    "Appearance" : "[^"]*"/)) {
                print substr(entry, RSTART + 21, RLENGTH - 22)
            }
        }'
}

# app_icon_sizes ICNS: the pixel sizes the icon file ICNS holds, one a line in ascending order, read by iconutil into an
# iconset (icon_32x32@2x.png holds 64 pixels); fails when iconutil cannot read it.
app_icon_sizes() {
    local work file name base
    work="$(mktemp -d "${TMPDIR:-/tmp}/fabric-icns.XXXXXX")" || return 1
    if ! iconutil --convert iconset --output "$work/AppIcon.iconset" "$1" >/dev/null 2>&1; then
        rm -rf "$work"
        return 1
    fi
    for file in "$work/AppIcon.iconset"/icon_*.png; do
        [[ -f "$file" ]] || continue
        name="${file##*/icon_}"
        base="${name%%x*}"
        if [[ "$name" == *@2x.png ]]; then
            echo $((base * 2))
        else
            echo "$base"
        fi
    done | sort -n -u
    rm -rf "$work"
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
    if app_plist_has CFBundleURLTypes "$plist"; then
        plutil -replace CFBundleURLTypes.1.CFBundleURLSchemes -json "[\"$identifier.audit\"]" "$plist" \
            || app_fail "cannot render the audit callback scheme" || return 1
    fi
    plutil -replace CFBundleIdentifier -string "$identifier.audit" "$plist" \
        && plutil -replace CFBundleDisplayName -string "Fabric Audit" "$plist" \
        && plutil -replace OSLogPreferences -json \
            "{\"$subsystem\":{\"DEFAULT-OPTIONS\":{\"Level\":{\"Enable\":\"Debug\",\"Persist\":\"Debug\"},\"Enable-Private-Data\":true}}}" \
            "$plist" \
        || app_fail "cannot render the audit Info.plist" || return 1
    rm -rf "$audit/Contents/Library/LaunchAgents"
    plutil -lint -s "$plist" || app_fail "$plist does not lint"
}
