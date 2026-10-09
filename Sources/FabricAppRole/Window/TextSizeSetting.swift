package import FabricTextLayout
package import Foundation

/// View › Bigger, Smaller and Actual Size (ES 1.8.8, 1.8.10 DESKTOP-08: the text size is a setting of its own,
/// independent of the appearance): the steps the commands move through, from 9 pt to 40 pt with 13 pt as Actual Size.
///
/// A size between two steps (set by an older build, or a future Settings slider) moves to the nearest step in the
/// direction asked, so a command always changes the size when it is enabled.
///
/// ```swift
/// if case .size(let bigger) = TextSizeSteps.step(from: current, .bigger) { apply(bigger) }
/// ```
nonisolated package enum TextSizeSteps {
    /// The sizes the commands offer, in points, smallest first.
    package static let points: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40]

    /// The size one step from `current` in `direction`, or that none lies that way.
    package static func step(from current: TextSize, _ direction: TextSizeDirection) -> TextSizeStep {
        let next: Double? =
            switch direction {
            case .bigger: points.first { $0 > current.points }
            case .smaller: points.last { $0 < current.points }
            }
        guard let next, let size = try? TextSize(points: next) else {
            return .atLimit
        }
        return .size(size)
    }
}

/// A direction of the text size commands.
nonisolated package enum TextSizeDirection: Sendable, Equatable {
    /// View › Bigger.
    case bigger
    /// View › Smaller.
    case smaller
}

/// Where a text size step lands.
nonisolated package enum TextSizeStep: Sendable, Equatable {
    /// This size.
    case size(TextSize)
    /// The size is already the largest or smallest step.
    case atLimit
}

/// The window's own settings that are not UI state of an account: the text size. They live in the app's user defaults
/// beside the window's autosaved frame, so they survive a damaged `ui.sqlite`; tests keep them in memory.
@MainActor
package protocol WindowPreferences: AnyObject {
    /// The body text size of timelines.
    var textSize: TextSize { get set }
}

/// The running app's preferences in its user defaults.
package final class DefaultsWindowPreferences: WindowPreferences {
    /// The key of the text size, in points.
    private static let textSizeKey = "FabricTextSize"
    /// The defaults.
    private let defaults: UserDefaults

    /// Preferences in `defaults`.
    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The stored size, or Actual Size when none or an invalid one is stored.
    package var textSize: TextSize {
        get {
            guard defaults.object(forKey: Self.textSizeKey) != nil, let size = try? TextSize(points: defaults.double(forKey: Self.textSizeKey)) else {
                return .standard
            }
            return size
        }
        set {
            defaults.set(newValue.points, forKey: Self.textSizeKey)
        }
    }
}

/// Preferences in memory, for in-process tests.
package final class MemoryWindowPreferences: WindowPreferences {
    /// The size.
    package var textSize: TextSize

    /// Preferences starting at `textSize`.
    package init(textSize: TextSize = .standard) {
        self.textSize = textSize
    }
}
