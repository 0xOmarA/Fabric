import FabricTestScratchTesting
import Testing

/// The wave-0 platform checks of PN 0.3 (W0-1 to W0-12), PN-P1 to PN-P6, the former manual checks PN-M1 to PN-M4 and
/// PN-M6 to PN-M8, PN-M9 (permission loss and regain, PN-D11) and EI's custody checks K12 and K13, owned by PLAN W0.7.
/// PN-M5 (the ring) stays with the ring presenter (W8.1, W10.1), because the probe posts no ring. PN-P1 to PN-P6 run
/// once per `ProbeBackend`: through the direct calls the wave-0 facts were recorded with, and through FabricPlatform's
/// production adapters, which is W10.1's acceptance re-run and must reproduce those facts.
///
/// Opt-in and serialized: they share one launchd label, one delivered-notification list, the login keychain and the
/// settings `FabricTestDriver` changes (`scripts/test.sh platform --opt-in`, PN 4.2). They run unattended once the
/// owner has granted the driver Accessibility (`Tests/Platform/ManualChecks.md`); every interface step (clicking
/// banners, answering the permission prompt, System Settings, Control Center, the Dock) is the driver's.
/// `SettingsGuard` wraps every check: none starts while a setting an earlier check changed cannot be restored, and none
/// ends with a changed setting without failing.
@Suite(
    .serialized, .enabled(if: PlatformSuite.isOptedIn, "opt-in: scripts/test.sh platform --opt-in"),
    .restoresSettingsAroundEachCheck, .scratchDirectory)
struct PlatformChecks {}
