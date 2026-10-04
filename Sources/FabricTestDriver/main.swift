// Entry point of the test-only Accessibility driver (PN 4.2; ES 1.13.7; PLAN W0.7).
//
// `scripts/bundle-test-driver.sh` assembles this executable into `build/Fabric Test Driver.app` (an LSUIElement
// application under `app.fabric.mac.testdriver`, signed with the owner's Apple Development identity) and the platform
// suite starts it through LaunchServices with `--channel <folder>`; it is never part of Fabric.app.
DriverProcess.run(CommandLine.arguments)
