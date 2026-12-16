import AppKit

@MainActor
enum WindowFacts {
    /// Offscreen accessories need a hard edge while drawing. Restore the live style on every exit.
    static func forceHardEdges(of window: NSWindow) -> @MainActor () -> Void {
        guard #available(macOS 26.1, *) else { return {} }
        var restore: [@MainActor () -> Void] = []
        if window.styleMask.contains(.titled) {
            for accessory in window.titlebarAccessoryViewControllers {
                let style = accessory.preferredScrollEdgeEffectStyle
                restore.append { accessory.preferredScrollEdgeEffectStyle = style }
                accessory.preferredScrollEdgeEffectStyle = .hard
            }
        }
        for split in splitViewControllers(under: window.contentViewController) {
            for item in split.splitViewItems {
                for accessory in item.topAlignedAccessoryViewControllers + item.bottomAlignedAccessoryViewControllers {
                    let style = accessory.preferredScrollEdgeEffectStyle
                    restore.append { accessory.preferredScrollEdgeEffectStyle = style }
                    accessory.preferredScrollEdgeEffectStyle = .hard
                }
            }
        }
        return { for put in restore.reversed() { put() } }
    }

    private static func splitViewControllers(under controller: NSViewController?) -> [NSSplitViewController] {
        guard let controller else {
            return []
        }
        let own = (controller as? NSSplitViewController).map { [$0] } ?? []
        return own + controller.children.flatMap(splitViewControllers(under:))
    }
}
