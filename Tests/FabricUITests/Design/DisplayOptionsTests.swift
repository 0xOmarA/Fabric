import AppKit
import FabricUI
import Foundation
import Observation
import Synchronization
import Testing

/// The display options of DESIGN.md 2.1 reach Fabric's own drawing: the production source reads the workspace and
/// follows its notification, and each setting changes what Fabric draws.
@MainActor
@Suite
struct DisplayOptionsTests {
    /// The production source reads all four settings from its workspace and re-reads them when the workspace posts
    /// `accessibilityDisplayOptionsDidChangeNotification`, telling observers; a fixed source keeps what it is given and a
    /// system source refuses injected values. The options then change Fabric's drawing: Increase Contrast adds the
    /// received bubble's edge and the content card's border, Reduce Motion turns a bubble's rise into an opacity fade,
    /// and Reduce Transparency and Increase Contrast raise the pending opacity rule's values as 2.6 lists them.
    @Test func displayOptionsReachFabricDrawing() async throws {
        // Arrange
        let workspace = SettableWorkspace()
        let source = DisplayOptionsSource.system(workspace: workspace)
        let before = source.options
        let observed = ObservationFlag()
        withObservationTracking { _ = source.options } onChange: { observed.set() }
        let bubble = BubbleLayer()
        bubble.frame = CGRect(x: 0, y: 0, width: 100, height: 32)
        let card = ContentCardView(content: ContentCardContent(symbol: .warning, title: "Title", body: "Body", buttons: []), options: .standard)

        // Act
        workspace.contrast = true
        workspace.motion = true
        workspace.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: workspace)
        let after = source.options
        source.set(.standard)
        let afterSet = source.options
        bubble.apply(BubbleStyle(side: .received, tail: .curled, variant: .received), appearance: .dark, options: after)
        let edgeWith = !bubble.edge.isHidden
        bubble.apply(BubbleStyle(side: .received, tail: .curled, variant: .received), appearance: .dark, options: before)
        let edgeWithout = !bubble.edge.isHidden
        card.options = after
        card.updateLayer()
        let borderWith = card.layer?.borderWidth
        card.options = before
        card.updateLayer()
        let borderWithout = card.layer?.borderWidth
        let rise = FabricMotion.animation(for: .bubbleSpring, property: .position, options: after)
        let riseStandard = FabricMotion.animation(for: .bubbleSpring, property: .position, options: before)
        let fixed = DisplayOptionsSource.fixed(.standard)
        fixed.set(DisplayOptions(transparency: .reduced))

        // Assert
        #expect(before == .standard)
        #expect(after == DisplayOptions(contrast: .increased, motion: .reduced))
        #expect(observed.value)
        #expect(afterSet == after)
        #expect(edgeWith && !edgeWithout)
        #expect(borderWith == 1 && borderWithout == 0)
        #expect(rise.keyPath == "opacity" && riseStandard.keyPath == "position")
        #expect(rise.duration == 0.15)
        #expect(fixed.options.transparency == .reduced)
        #expect(OpacityRole.bubblePending.opacity(.high) > OpacityRole.bubblePending.opacity(.standard))
    }

    /// `DisplayOptions.reading` maps each workspace setting to its own field.
    @Test func eachWorkspaceSettingMapsToItsOwnOption() {
        // Arrange
        let workspace = SettableWorkspace()

        // Act
        var readings: [DisplayOptions] = []
        workspace.transparency = true
        readings.append(.reading(workspace))
        workspace.transparency = false
        workspace.contrast = true
        readings.append(.reading(workspace))
        workspace.contrast = false
        workspace.motion = true
        readings.append(.reading(workspace))
        workspace.motion = false
        workspace.differentiation = true
        readings.append(.reading(workspace))

        // Assert
        #expect(readings == [
            DisplayOptions(transparency: .reduced), DisplayOptions(contrast: .increased), DisplayOptions(motion: .reduced),
            DisplayOptions(differentiation: .withoutColour),
        ])
    }
}

/// A workspace whose accessibility display settings a test sets.
final class SettableWorkspace: NSWorkspace {
    /// Reduce Transparency.
    var transparency = false
    /// Increase Contrast.
    var contrast = false
    /// Reduce Motion.
    var motion = false
    /// Differentiate Without Color.
    var differentiation = false

    /// Reduce Transparency as set.
    override var accessibilityDisplayShouldReduceTransparency: Bool {
        transparency
    }

    /// Increase Contrast as set.
    override var accessibilityDisplayShouldIncreaseContrast: Bool {
        contrast
    }

    /// Reduce Motion as set.
    override var accessibilityDisplayShouldReduceMotion: Bool {
        motion
    }

    /// Differentiate Without Color as set.
    override var accessibilityDisplayShouldDifferentiateWithoutColor: Bool {
        differentiation
    }
}

/// Whether an observation fired.
final class ObservationFlag: Sendable {
    /// The flag.
    private let state = Mutex(false)

    /// Whether the observation fired.
    var value: Bool {
        state.withLock { $0 }
    }

    /// Marks the observation as fired.
    func set() {
        state.withLock { $0 = true }
    }
}
