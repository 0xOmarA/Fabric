# The gui-suite bundle the bundle checks of FabricSystemTests copy (`GuiAgentBundle.assemble`), assembled once per run
# by scripts/test.sh (`system`, `gui`, `all`) and scripts/test-target.sh (a run that holds FabricSystemTests), before any
# test process starts, and named to the tests in FABRIC_GUI_BUNDLE.
#
# It is assembled as the acceptance runner assembles its shared bundle (scripts/acceptance/kit.py `build_shared`):
# `scripts/bundle.sh --suite gui --configuration debug` on the run's own build folder, so it links the products the
# run's debug build just made and compiles nothing the run did not, signed with the hardened runtime and the
# entitlements of a production bundle. Its identifier is GUI_BUNDLE_IDENTIFIER, never an identity a person runs and
# never the tests channel's `app.fabric.mac.tests`: an identifier no run ever asked for notification permission, so
# nothing any copy posts reaches the screen, and a suite bundle never asks. Each test clones it into its own scratch
# folder (`cp -c`), so a test that changes its copy (an update installed in place) changes no other test's.
#
# Usage (sourced): gui_bundle_assemble SCRATCH OUTPUT [CONFIGURATION] [--skip-build] prints the bundle's path.
# SCRATCH may be empty (SwiftPM's default); CONFIGURATION defaults to debug. Only skip the build with current
# debug products in SCRATCH. Needs REPO_ROOT.

# The identifier of every copy the bundle checks launch.
GUI_BUNDLE_IDENTIFIER=app.fabric.mac.bundlecheck

gui_bundle_assemble() {
    local scratch="$1" output="$2" configuration="${3:-debug}" plist arguments=()
    mkdir -p "$output" || return 1
    plist="$output/Identity.plist"
    cp "$REPO_ROOT/Packaging/Identity.plist" "$plist" || return 1
    /usr/bin/plutil -replace Bundles.tests.BundleIdentifier -string "$GUI_BUNDLE_IDENTIFIER" "$plist" || return 1
    [[ -n "$scratch" ]] && arguments+=(--scratch-path "$scratch")
    [[ "${4:-}" == --skip-build ]] && arguments+=(--skip-build)
    "$REPO_ROOT/scripts/bundle.sh" assemble --suite gui --configuration "$configuration" --identity-plist "$plist" --output "$output" \
        ${arguments[@]+"${arguments[@]}"} >&2 || return 1
    [[ -d "$output/Fabric.app" ]] || { echo "gui-bundle.sh: bundle.sh left no $output/Fabric.app" >&2; return 1; }
    echo "$output/Fabric.app"
}

# gui_bundle_jobs_sweep FOLDER: removes every scratch agent job of the bundle checks (`AgentJob`, label
# `app.fabric.mac.tests.guitest.<uuid>`) whose plist lies under FOLDER, the run's own temporary folder. A check stopped
# by the watchdog or the limiter never runs its own teardown, and its job, loaded with KeepAlive, would stay in the
# user's session holding the copy's Mach service, so the next run's agent could not listen on it (measured 2026-11-16).
# Only this run's jobs: a job whose plist lies anywhere else is left alone. FABRIC_LAUNCHCTL replaces launchctl in the
# runner's own tests.
gui_bundle_jobs_sweep() {
    local folder="$1" domain label path launchctl="${FABRIC_LAUNCHCTL:-/bin/launchctl}"
    [[ -n "$folder" ]] || return 0
    domain="gui/$(id -u)"
    for label in $("$launchctl" list 2>/dev/null | /usr/bin/awk '$3 ~ /^app\.fabric\.mac\.tests\.guitest\./ {print $3}'); do
        path="$("$launchctl" print "$domain/$label" 2>/dev/null | /usr/bin/awk '/^[[:space:]]*path = / {print $3; exit}')"
        [[ -n "$path" && "$path" == "$folder"/* ]] || continue
        "$launchctl" bootout "$domain/$label" 2>/dev/null && echo "gui-bundle.sh: removed the left-over agent job $label" >&2
    done
    return 0
}
