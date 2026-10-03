import Testing

/// The automatable wave-0 platform checks of PN 0.3 (W0-6, W0-7, W0-9, W0-11, W0-12 and the automated part of
/// W0-3), PN-P1 to PN-P6 and EI's custody checks K12 and K13, owned by PLAN W0.7.
///
/// Opt-in and serialized: they share one launchd label, one delivered-notification list and the login keychain,
/// and they need the owner present (`scripts/test.sh platform --opt-in`, PN 4.2). The manual checks PN-M1 to
/// PN-M8 are described in `Tests/Platform/ManualChecks.md`.
@Suite(.serialized, .enabled(if: PlatformSuite.isOptedIn, "opt-in: scripts/test.sh platform --opt-in, owner present"))
struct PlatformChecks {}
