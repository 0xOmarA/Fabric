internal import AppKit

/// The menu-bar extras (the clock, Control Center, Focus), found by hit-testing the menu bar.
///
/// Up to macOS 26 the extras were children of the `AXExtrasMenuBar` attribute of the process drawing them. macOS 27
/// still names that attribute but returns no value for it, and draws each extra as an `AXMenuBarItem` of subrole
/// `AXMenuExtra` in a window of its own that neither `AXWindows` nor `AXChildren` lists. The one route that reaches
/// them is the system-wide hit test, so the menu bar of every screen is probed from its right end, where the system
/// extras sit, in steps narrower than an extra, until the extra with the identifier asked for is found.
enum MenuExtras {
    /// The horizontal distance between two probes, narrower than the narrowest extra.
    private static let step = 10.0

    /// How far from the right end of a menu bar the probes go; the system extras sit in this stretch.
    private static let reach = 900.0

    /// The extra whose `AXIdentifier` is `identifier` (`com.apple.menuextra.clock`), on any screen's menu bar;
    /// nothing when no probe before `deadline` hit it (also when the menu bar is hidden).
    static func item(_ identifier: String, within deadline: Deadline) -> AXNode? {
        probePoints().until(deadline).lazy
            .compactMap { AccessibilityCalls.element(at: $0).map(AXNode.init) }
            .compactMap(extra(containing:))
            .first { $0.identifier == identifier }
    }

    /// The probe points: the vertical middle of each screen's menu bar, from its right end leftwards, in the global
    /// top-left coordinates of the Accessibility API.
    private static func probePoints() -> [CGPoint] {
        guard let primary = NSScreen.screens.first else {
            return []
        }
        return NSScreen.screens.flatMap { screen in
            let menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
            let middle = primary.frame.maxY - screen.frame.maxY + menuBarHeight / 2
            let right = screen.frame.maxX - step / 2
            return stride(from: right, to: max(screen.frame.minX, right - reach), by: -step).map {
                CGPoint(x: $0, y: middle)
            }
        }
    }

    /// The extra `node` belongs to: itself or its closest ancestor of subrole `AXMenuExtra`.
    private static func extra(containing node: AXNode) -> AXNode? {
        sequence(first: node) { $0.parent }.prefix(4).first { $0.subrole == "AXMenuExtra" }
    }
}
