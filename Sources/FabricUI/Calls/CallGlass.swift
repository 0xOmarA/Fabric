package import AppKit
internal import FabricComponents
internal import QuartzCore

/// Glass views inside a glass container are drawn by the container whatever their `isHidden` says, so the call
/// surfaces add and remove them instead of hiding them.
@MainActor
enum GlassPresence {
    /// Puts `view` in `parent` when `shown`, at the top of its siblings, and takes it out otherwise.
    static func set(_ view: NSView, shown: Bool, in parent: NSView) {
        let present = parent.subviews.contains(view)
        if shown && !present {
            parent.addSubview(view)
        } else if !shown && present {
            view.removeFromSuperview()
        }
    }

    /// Whether `view` is in `parent`.
    static func isShown(_ view: NSView, in parent: NSView) -> Bool {
        parent.subviews.contains(view)
    }
}

/// The type sizes of the call surfaces (DESIGN.md 3.25.2 to 3.25.6).
nonisolated enum CallType {
    /// Title and control bands use opposite ends of the same palette.
    @MainActor static func bandColours(_ appearance: NSAppearance) -> (NSColor, NSColor) {
        let design = DesignAppearance(appearance)
        return (FabricColor.resolved(.callBandLight, in: design).color, FabricColor.resolved(.callBandDark, in: design).color)
    }
    /// The ended window's name: 17 pt Bold.
    static var windowName: NSFont { FabricFont.font(size: CallVisualMetrics.prominentTitleType, weight: .bold, design: .standard) }
    /// The status pill and the ended window's reason: 12 pt Semibold with tabular digits.
    static var status: NSFont { FabricFont.font(size: CallVisualMetrics.statusType, weight: .semibold, design: .monospacedDigits) }
    /// The held label over the stage: 22 pt Bold.
    static var held: NSFont { FabricFont.font(size: CallVisualMetrics.heldType, weight: .bold, design: .standard) }
    /// A key of the call's keypad: 22 pt Regular with digits of one width.
    static var keypadKey: NSFont { FabricFont.font(size: CallVisualMetrics.keypadType, weight: .regular, design: .monospacedDigits) }
    /// The ring mirror's sentence: 15 pt, the caller's name in Bold.
    static var mirrorSentence: NSFont { FabricFont.font(size: RingInvitationMetrics.typeSize, weight: .regular, design: .standard) }
    /// The ring mirror's caller: 15 pt Bold.
    static var mirrorName: NSFont { FabricFont.font(size: RingInvitationMetrics.typeSize, weight: .bold, design: .standard) }
    /// The docked bar's title: 17 pt Bold.
    static var dockTitle: NSFont { FabricFont.font(size: CallVisualMetrics.prominentTitleType, weight: .bold, design: .standard) }
    /// The "Sharing Screen" capsule: 12 pt Semibold.
    static var sharing: NSFont { FabricFont.font(size: CallVisualMetrics.statusType, weight: .semibold, design: .standard) }
}

/// The identifiers through which the call surfaces name their design regions (DESIGN.md 5.5: `fabric.design.<region>`),
/// so `GlassAudit` reads each glass host by region.
nonisolated enum CallRegion {
    /// The large window's control row and title (`call-controls`).
    static let controls = NSUserInterfaceItemIdentifier("fabric.design.call-controls")
    /// The small window's control row (`call-audio-controls`).
    static let audioControls = NSUserInterfaceItemIdentifier("fabric.design.call-audio-controls")
    /// The ended window's Close and Call Back (`call-ended-actions`).
    static let endedActions = NSUserInterfaceItemIdentifier("fabric.design.call-ended-actions")
    /// The ring mirror (`ring-mirror`).
    static let ringMirror = NSUserInterfaceItemIdentifier("fabric.design.ring-mirror")
    /// The docked call bar at the foot of the main window (`call-capsule`).
    static let callCapsule = NSUserInterfaceItemIdentifier("fabric.design.call-capsule")
}

/// Binds a participant or screen-share preview to the shared tile.
package final class CallTileView: CallPreviewTileView {
    /// Which call state this tile represents.
    package let kind: CallTile

    /// Provides the localized share caption and the camera's accessibility name.
    init(kind: CallTile) {
        self.kind = kind
        super.init(
            caption: kind == .sharePreview ? CallStrings.sharingScreen : nil, font: CallType.sharing,
            radius: FabricMetric[.selfViewRadius],
            colours: {
                let a = DesignAppearance($0)
                return (
                    FabricColor.resolved(.callTileEdge, in: a).color, FabricColor.resolved(.callStage, in: a).color,
                    FabricColor.resolved(.callPill, in: a).color, FabricColor.resolved(.glassLabel, in: a).color)
            })
        switch kind {
        case .selfCamera: setAccessibilityLabel(CallStrings.yourCamera)
        case .sharePreview: setAccessibilityLabel(CallStrings.sharingScreen)
        case .peerCamera: break
        }
    }

    /// The tile requires the active call's display kind.
    package required init?(coder: NSCoder) { nil }
}
