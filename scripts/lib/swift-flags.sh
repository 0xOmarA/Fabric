# The debug build that scripts/test.sh and scripts/lint.sh share (BB 1.7, L6). Sourced, never run.
#
# Every debug build of a Sources target writes the target's symbol graph into the package's `.build/symbolgraphs`
# (the `-emit-symbol-graph` flags are swift settings of Package.swift, so a bare `swift build` writes them too and no
# build invalidates another's work). Lint's L6 reads the graphs there right after the build instead of building
# again and extracting them module by module: scripts/test.sh calls `lint.sh --rules L6 --symbol-graphs` after its
# build, and a standalone `scripts/lint.sh` that selects L6 runs the same incremental build with the same options
# first. The compiler rewrites the graph of a module whose content changed and leaves the others, which are current.

# The Swift Testing macros plugin, which the Command Line Tools' compiler does not find on its own (BB F16).
FABRIC_TESTING_MACROS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"

# fabric_symbol_graph_folder ROOT: prints the folder the debug build of the package at ROOT writes the symbol graphs
# to, whatever build folder it uses (Package.swift names it).
fabric_symbol_graph_folder() {
    printf '%s/.build/symbolgraphs\n' "$1"
}

# fabric_debug_swift_flags CACHE SCRATCH: sets the array FABRIC_DEBUG_SWIFT_FLAGS to the options of the debug
# `swift build` and `swift test` calls: the SwiftPM cache CACHE, the build folder SCRATCH (none when empty, so the
# default `.build` stays the default) and the Testing macros plugin under the Command Line Tools.
fabric_debug_swift_flags() {
    FABRIC_DEBUG_SWIFT_FLAGS=(--cache-path "$1")
    case "$(xcode-select -p 2>/dev/null)" in
        */CommandLineTools*) FABRIC_DEBUG_SWIFT_FLAGS+=(-Xswiftc -load-plugin-library -Xswiftc "$FABRIC_TESTING_MACROS") ;;
    esac
    [[ -n "$2" ]] && FABRIC_DEBUG_SWIFT_FLAGS+=(--scratch-path "$2")
    return 0
}

# Executables each test target starts from the build folder. SwiftPM's --target does not
# build these for us. Both the suite planner and the single-target runner use this list.
fabric_runtime_products() {
    case "$1" in
        FabricSystemTests) FABRIC_RUNTIME_PRODUCTS=(FabricHost Fabric) ;;
        FabricInteropTests | FabricCapabilityTests) FABRIC_RUNTIME_PRODUCTS=(FabricHost) ;;
        FabricMCPRelayTests) FABRIC_RUNTIME_PRODUCTS=(FabricMCPBridge) ;;
        FabricPlatformChecks) FABRIC_RUNTIME_PRODUCTS=(Fabric) ;;
        *) FABRIC_RUNTIME_PRODUCTS=() ;;
    esac
}
