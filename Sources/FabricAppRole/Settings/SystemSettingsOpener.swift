package import AppKit

/// Opens a pane of System Settings (ES 1.8.11: the banners' and the panes' fixes open the right pane), so in-process
/// tests record which pane a button asked for instead of opening System Settings on the machine.
@MainActor
package protocol SystemSettingsOpening: AnyObject {
    /// Opens `pane`.
    func open(_ pane: SystemSettingsPane)
}

/// A pane of System Settings the app sends the user to.
nonisolated package enum SystemSettingsPane: Sendable, Equatable {
    /// Fabric's own page in System Settings › Notifications (PN 1.8.1: one permission for both roles).
    case notifications(bundleIdentifier: String)
    /// Privacy & Security › Camera.
    case cameraPrivacy
    /// Privacy & Security › Microphone.
    case microphonePrivacy
    /// Privacy & Security › Screen & System Audio Recording, which a refused screen share points to.
    case screenRecordingPrivacy
    /// Privacy & Security › Location Services, which a refused Location points to.
    case locationPrivacy

    /// The URL that opens the pane.
    package var url: URL? {
        switch self {
        case .notifications(let bundle): URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundle)")
        case .cameraPrivacy: URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera")
        case .microphonePrivacy: URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone")
        case .screenRecordingPrivacy: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .locationPrivacy: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        }
    }
}

/// The running app's opener: `NSWorkspace` opens the pane's URL.
package final class WorkspaceSettingsOpener: SystemSettingsOpening {
    /// The opener.
    package init() {}

    /// Opens `pane` in System Settings.
    package func open(_ pane: SystemSettingsPane) {
        guard let url = pane.url else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
