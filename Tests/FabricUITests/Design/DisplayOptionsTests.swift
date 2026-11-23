import AppKit
import FabricComponents
@testable import FabricUI
import FabricMedia
import Foundation
import Synchronization
import Testing

/// The display options of DESIGN.md 2.1 reach Fabric's own drawing: the production source reads the workspace and
/// follows its notification, and each setting changes what Fabric draws.
@MainActor
@Suite
struct DisplayOptionsTests {
    /// The production source reads all four settings from its workspace and re-reads them when the workspace posts
    /// `accessibilityDisplayOptionsDidChangeNotification`, telling observers; a fixed source keeps what it is given and a
    /// system source refuses injected values. Each change of the options or of the window's key state redraws the
    /// field and the list wash exactly once, an unchanged one redraws nothing, Increase Contrast gives the card its
    /// `cardEdge`, and Reduce Motion turns a move into an opacity fade over `quick` (2.9.9).
    @Test func displayOptionsAndKeyStateRedrawOnce() async throws {
        // Arrange
        let workspace = SettableWorkspace()
        let source = DisplayOptionsSource.system(workspace: workspace)
        let before = source.options
        let observed = ObservationFlag()
        let registration = source.observe { _ in observed.set() }
        let window = OffscreenShell(options: source)
        window.display()
        let fieldBefore = window.field.drawCount, washBefore = window.wash.drawCount

        // Act
        workspace.contrast = true
        workspace.motion = true
        workspace.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: workspace)
        let after = source.options
        window.display()
        let afterOptions = [window.field.drawCount - fieldBefore, window.wash.drawCount - washBefore]
        workspace.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: workspace)
        window.display()
        let afterSameOptions = [window.field.drawCount - fieldBefore, window.wash.drawCount - washBefore]
        window.state.update(keyState: .notKey)
        window.display()
        let afterKey = [window.field.drawCount - fieldBefore, window.wash.drawCount - washBefore]
        window.state.update(keyState: .notKey)
        window.display()
        let afterSameKey = [window.field.drawCount - fieldBefore, window.wash.drawCount - washBefore]
        window.card.layoutSubtreeIfNeeded()
        let edge = window.card.edgeWidth
        source.set(.standard)
        let afterSet = source.options
        let rise = FabricMotion.animation(for: .standard, property: .position, options: after)
        let riseStandard = FabricMotion.animation(for: .standard, property: .position, options: before)
        let fixed = DisplayOptionsSource.fixed(.standard)
        fixed.set(DisplayOptions(transparency: .reduced))

        // Assert
        #expect(before == .standard)
        #expect(after == DisplayOptions(contrast: .increased, motion: .reduced))
        #expect(observed.value)
        registration.cancel()
        #expect(afterOptions as [Int] == [1, 1])
        #expect(afterSameOptions as [Int] == [1, 1])
        #expect(afterKey as [Int] == [2, 2])
        #expect(afterSameKey as [Int] == [2, 2])
        #expect(edge == 1)
        #expect(afterSet == after)
        #expect(rise.keyPath == "opacity" && riseStandard.keyPath == "position")
        #expect(rise.duration == 0.15)
        #expect(fixed.options.transparency == .reduced)
    }

    /// The notification re-reads autoplay while following the Mac. A local override wins until Use System Setting returns.
    @Test func autoplayFollowsSystemChangesWithoutReloading() {
        // Arrange
        let workspace = SettableWorkspace()
        let center = NotificationCenter()
        var systemAllows = true
        let source = DisplayOptionsSource.system(workspace: workspace, center: center, animatedImages: { systemAllows })
        let initial = source.options.autoplay
        var observed: [AutoplaySetting] = []
        let registration = source.observe { observed.append($0.autoplay) }

        // Act
        systemAllows = false
        center.post(name: AccessibilityNotificationIsland.animatedImagesEnabledDidChangeNotification, object: nil)
        source.animatedImagePreference = .on
        systemAllows = true
        center.post(name: AccessibilityNotificationIsland.animatedImagesEnabledDidChangeNotification, object: nil)
        systemAllows = false
        center.post(name: AccessibilityNotificationIsland.animatedImagesEnabledDidChangeNotification, object: nil)
        let explicitOn = source.options.autoplay
        source.animatedImagePreference = .system

        // Assert
        #expect(initial == .on)
        #expect(explicitOn == .on)
        #expect(source.options.autoplay == .off)
        #expect(observed == [.off, .on, .off])
        registration.cancel()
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
