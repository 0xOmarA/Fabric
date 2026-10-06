/// Entry point of the test-only platform probe (backbone 1.1; PLAN W0.7).
///
/// The `platform` suite bundles this executable as `Contents/MacOS/Fabric` of the scratch bundle
/// `app.fabric.mac.platformtest`, so launchd starts it from the checked-in launch-agent plist exactly as it will
/// start the production executable, and LaunchServices starts it exactly as it starts the app. The role is chosen
/// by FabricCore's `LaunchRole.select`, the same parser `Sources/Fabric/main.swift` calls; the probe's own option
/// `--platform-probe=<name>` selects one-shot probes and is never role-like. The entry point is asynchronous, so a
/// role performs its asynchronous platform calls (the production adapters, W10.1) in structured tasks under it.
await ProbeProcess.run(CommandLine.arguments)
