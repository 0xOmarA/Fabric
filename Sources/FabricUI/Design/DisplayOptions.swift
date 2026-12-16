package import AppKit
package import FabricMedia
internal import FabricCore
internal import FabricPresentation
internal import SwiftUI

/// The accessibility display settings Fabric's own drawing follows (DESIGN.md 2.1, 2.9, 2.10, C42): the four display
/// options and Auto-play animated images.
///
/// Production reads them from `NSWorkspace` through `DisplayOptionsSource.system()`; tests and the render harness inject
/// values through `DisplayOptionsSource.fixed(_:)`. Only Fabric's own drawing reads them (bubble edges, the reply
/// overlay's blur, dims, motion); system controls follow the real setting by themselves. Each setting is an enum, so
/// a reading is never a bare flag that could be read the wrong way round.
///
/// ```swift
/// let options = DisplayOptions(contrast: .increased)
/// bubble.apply(BubbleStyle(...), options: options)     // adds the received-bubble edge
/// ```
nonisolated package struct DisplayOptions: Sendable, Hashable {
    /// Reduce Transparency.
    package var transparency: TransparencySetting
    /// Increase Contrast.
    package var contrast: ContrastSetting
    /// Reduce Motion.
    package var motion: MotionSetting
    /// Differentiate Without Color.
    package var differentiation: DifferentiationSetting
    /// Auto-play animated images (System Settings › Accessibility › Display): off keeps an animated picture on its first
    /// frame with the play circle (DESIGN C42, CR-W14-26).
    package var autoplay: AutoplaySetting

    /// Options with every setting given; the defaults are the system's own defaults (every setting off).
    package init(
        transparency: TransparencySetting = .standard, contrast: ContrastSetting = .standard, motion: MotionSetting = .standard,
        differentiation: DifferentiationSetting = .colour, autoplay: AutoplaySetting = .on
    ) {
        self.transparency = transparency
        self.contrast = contrast
        self.motion = motion
        self.differentiation = differentiation
        self.autoplay = autoplay
    }

    /// Every setting off, as a Mac ships.
    package static let standard = DisplayOptions()

    /// The settings `workspace` reports now.
    @MainActor
    package static func reading(
        _ workspace: NSWorkspace, animatedImages: Bool? = nil
    ) -> DisplayOptions {
        DisplayOptions(
            transparency: workspace.accessibilityDisplayShouldReduceTransparency ? .reduced : .standard,
            contrast: workspace.accessibilityDisplayShouldIncreaseContrast ? .increased : .standard,
            motion: workspace.accessibilityDisplayShouldReduceMotion ? .reduced : .standard,
            differentiation: workspace.accessibilityDisplayShouldDifferentiateWithoutColor ? .withoutColour : .colour,
            autoplay: (animatedImages ?? AccessibilityNotificationIsland.animatedImagesEnabled) ? .on : .off)
    }
}

/// The local choice for animation. The default continues to follow the Mac's setting.
nonisolated package enum AnimatedImagePreference: String, Sendable, CaseIterable {
    /// Follow macOS as its setting changes.
    case system
    /// Allow automatic playback in Fabric.
    case on
    /// Keep animated images still until played.
    case off

    /// The setting Fabric uses for this choice.
    func resolve(_ system: AutoplaySetting) -> AutoplaySetting {
        switch self {
        case .system: system
        case .on: .on
        case .off: .off
        }
    }
}

/// Reduce Transparency: blur and translucent dims become opaque (DESIGN.md 2.9).
nonisolated package enum TransparencySetting: Sendable, Hashable, CaseIterable {
    /// Blur and translucent dims as designed.
    case standard
    /// The reply overlay's blur becomes `overlayOpaque` and dims become 70 percent opaque.
    case reduced
}

/// Increase Contrast: the high-contrast colour values and the received-bubble and card edges (DESIGN.md 2.6).
nonisolated package enum ContrastSetting: Sendable, Hashable, CaseIterable {
    /// Standard contrast.
    case standard
    /// Increased contrast: edges on received bubbles and cards.
    case increased
}

extension ContrastSetting {
    /// Resolve a fixed role for SwiftUI with the same contrast as AppKit.
    func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: self))
    }

    /// The contrast an appearance of the four belongs to: a view handed a `DesignAppearance` (the gallery's and the
    /// states' factories) gives its own colours, and the controls it builds, the same contrast.
    package init(_ appearance: DesignAppearance) {
        self = appearance.isHighContrast ? .increased : .standard
    }
}

/// Reduce Motion: every move, scale and spring becomes an opacity fade (DESIGN.md 2.10).
nonisolated package enum MotionSetting: Sendable, Hashable, CaseIterable {
    /// Motion as designed.
    case standard
    /// Opacity fades of `quick` only.
    case reduced
}

/// Differentiate Without Color. Fabric's marks already differ in shape (C3), so nothing changes with it; it is read so
/// a future mark that differs only in colour has the setting at hand.
nonisolated package enum DifferentiationSetting: Sendable, Hashable, CaseIterable {
    /// Colour may carry meaning together with shape.
    case colour
    /// Meaning must not rest on colour alone.
    case withoutColour
}

/// Where Fabric's drawing reads the display options: the system's settings, followed live, or fixed values.
///
/// Views take a source, read `options` when they draw and register with `observe(_:)`, so a change of the system
/// setting redraws them. `system()` is what the app composes; the render harness and tests use `fixed(_:)`.
///
/// ```swift
/// let source = DisplayOptionsSource.system()
/// let options = source.options
/// ```
@MainActor
package final class DisplayOptionsSource {
    /// The handlers told of each change, by the number of their registration.
    private var handlers: [UInt64: (DisplayOptions) -> Void] = [:]
    /// The number of the last registration.
    private var lastHandler: UInt64 = 0
    /// What the source reads from, and whether it follows changes.
    private let origin: DisplayOptionsOrigin
    /// The current system or injected options, before the local autoplay preference.
    private var stored: DisplayOptions
    /// The local autoplay preference. System updates continue to be read while it is overridden.
    package var animatedImagePreference = AnimatedImagePreference.system {
        didSet {
            notify(from: applying(oldValue))
        }
    }
    /// The observations of the workspace's notification and of the autoplay setting's, kept while the source lives.
    private var observations: [NotificationObservation] = []

    /// A source over `origin` starting at `options`.
    private init(origin: DisplayOptionsOrigin, options: DisplayOptions) {
        self.origin = origin
        self.stored = options
    }

    /// The source the app composes: `NSWorkspace.shared`'s settings, re-read whenever the workspace posts
    /// `accessibilityDisplayOptionsDidChangeNotification` or the autoplay setting posts its change.
    package static func system(workspace: NSWorkspace = .shared) -> DisplayOptionsSource {
        system(workspace: workspace, center: .default, animatedImages: { AccessibilityNotificationIsland.animatedImagesEnabled })
    }

    /// A system source with an injectable reader and notification center for the autoplay setting.
    static func system(workspace: NSWorkspace, center: NotificationCenter, animatedImages: @escaping () -> Bool) -> DisplayOptionsSource {
        let read = { DisplayOptions.reading(workspace, animatedImages: animatedImages()) }
        let source = DisplayOptionsSource(origin: .workspace(read), options: read())
        source.observations = [
            NotificationObservation(
                center: workspace.notificationCenter, names: [NSWorkspace.accessibilityDisplayOptionsDidChangeNotification], object: workspace,
                delivery: .mainQueue
            ) { [weak source] in
                source?.refresh()
            },
            NotificationObservation(
                center: center, names: [AccessibilityNotificationIsland.animatedImagesEnabledDidChangeNotification], object: nil, delivery: .mainQueue
            ) { [weak source] in
                source?.refresh()
            },
        ]
        return source
    }

    /// The process's source of the system's settings: what Fabric's drawing reads unless a caller injects another.
    package static let shared = DisplayOptionsSource.system()

    /// A source with fixed options, for the render harness and tests.
    package static func fixed(_ options: DisplayOptions) -> DisplayOptionsSource {
        DisplayOptionsSource(origin: .fixed, options: options)
    }

    /// The options Fabric's drawing uses now.
    package var options: DisplayOptions {
        applying(animatedImagePreference)
    }

    /// The drawing options with the local autoplay preference applied.
    private func applying(_ preference: AnimatedImagePreference) -> DisplayOptions {
        var effective = stored
        effective.autoplay = preference.resolve(stored.autoplay)
        return effective
    }

    /// Calls `handler` with the new options at every change until the returned registration is cancelled.
    package func observe(_ handler: @escaping (DisplayOptions) -> Void) -> DisplayOptionsRegistration {
        lastHandler &+= 1
        let number = lastHandler
        handlers[number] = handler
        return DisplayOptionsRegistration { [weak self] in
            self?.handlers[number] = nil
        }
    }

    /// Replaces fixed options (the render harness moves through the matrix of DESIGN.md 5.3 with one source); a
    /// system source ignores it, because the system's settings are the only truth there.
    package func set(_ options: DisplayOptions) {
        guard case .fixed = origin else {
            return
        }
        update(options)
    }

    /// Re-reads the workspace's settings; a fixed source keeps its options.
    package func refresh() {
        guard case .workspace(let read) = origin else {
            return
        }
        update(read())
    }

    /// Stores `options` and tells observers when they differ from the current ones.
    private func update(_ options: DisplayOptions) {
        let previous = self.options
        stored = options
        notify(from: previous)
    }

    /// Tells observers when the drawing options changed.
    private func notify(from previous: DisplayOptions) {
        let current = options
        guard current != previous else {
            return
        }
        for handler in handlers.values {
            handler(current)
        }
    }
}

/// What a `DisplayOptionsSource` reads.
@MainActor
private enum DisplayOptionsOrigin {
    /// The settings of a workspace, followed live.
    case workspace(() -> DisplayOptions)
    /// Values injected by the render harness or a test.
    case fixed
}

/// A registration of `DisplayOptionsSource.observe(_:)`; cancelling it stops the calls.
@MainActor
package final class DisplayOptionsRegistration {
    /// Removes the handler.
    private let removal: () -> Void

    /// A registration that `removal` ends.
    init(removal: @escaping () -> Void) {
        self.removal = removal
    }

    /// Stops the calls.
    package func cancel() {
        removal()
    }
}
