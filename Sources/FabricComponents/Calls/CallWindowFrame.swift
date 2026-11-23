package import AppKit

/// The native call panel's chrome, drawn dark in either system appearance.
package enum CallWindowFrame {
    /// Places the host's call stage underneath the transparent native title bar.
    package static func install(in panel: NSPanel, content: NSViewController) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentViewController = content
    }

    /// Makes the call stage dark and keeps the incoming appearance's contrast setting.
    package static func darkAppearance(matching appearance: NSAppearance?) -> NSAppearance.Name {
        let names: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        let match = appearance?.bestMatch(from: names)
        return match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua ? .accessibilityHighContrastDarkAqua : .darkAqua
    }
}
