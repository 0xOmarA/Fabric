package import Foundation

/// Draws every string in the app without macOS font smoothing, the way Slack's desktop app draws its text
/// (`-webkit-font-smoothing: antialiased`): plain grayscale antialiasing with no stroke thickening.
///
/// With smoothing on, macOS thickens light text on a dark background. Measured on 2026-12-04 in window-server stills
/// of the same strings at the same widths, Fabric's dark-mode text drew 19 to 32% more ink than Slack's. With smoothing
/// off, the ink matched Slack's within 0.1%.
///
/// The switch is `AppleFontSmoothing` 0 in the process's volatile argument domain, the domain an
/// `-AppleFontSmoothing 0` launch argument fills (see `SuiteAutoFillChoice`). It outranks the person's own global
/// setting and lasts only as long as the process. Nothing is written, so other apps see nothing. It must be set before
/// AppKit draws any text, so the app role sets it as it starts, before any window exists.
///
/// ```swift
/// TextSmoothing.apply(to: .standard)   // as the app role starts, before any window
/// ```
nonisolated package enum TextSmoothing {
    /// The default AppKit and Core Text read for font smoothing. 0 turns smoothing off.
    package static let key = "AppleFontSmoothing"

    /// Turns font smoothing off for this process, keeping the arguments it was started with.
    package static func apply(to defaults: UserDefaults) {
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = 0
        // A volatile domain is replaced whole. Setting one that already exists raises, so the old one goes first.
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}
