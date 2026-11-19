/// Whether an animated image plays (ES 1.5.4, DESIGN C42): only with the autoplay setting on, Reduce Motion off, the cell
/// visible, its window key and the app active. The two settings keep it still on its first frame with a play circle;
/// a hidden cell, a window that is not key or an inactive app only hold it on the frame it shows, with nothing over it,
/// until the condition ends.
///
/// ```swift
/// switch AnimationPolicy.decide(conditions) { case .play: ...; case .hold: ...; case .still: ... }
/// ```
package enum AnimationPolicy {
    /// The decision for `conditions`.
    package static func decide(_ conditions: AnimationConditions) -> AnimationDecision {
        switch (conditions.autoplay, conditions.motion, conditions.visibility, conditions.window, conditions.app) {
        case (.off, _, _, _, _), (_, .reduced, _, _, _): .still
        case (.on, .full, .visible, .key, .active): .play
        case (.on, .full, .hidden, _, _), (.on, .full, _, .notKey, _), (.on, .full, _, _, .inactive): .hold
        }
    }

    /// The decision for `conditions` once the person asked for one playing (the play circle, Return or the Play action):
    /// the settings no longer keep it still, and the cell, the window and the app still hold it.
    package static func decideAsked(_ conditions: AnimationConditions) -> AnimationDecision {
        decide(
            AnimationConditions(
                autoplay: .on, motion: .full, visibility: conditions.visibility, window: conditions.window, app: conditions.app))
    }
}

/// Everything the animation decision depends on.
package struct AnimationConditions: Sendable, Hashable {
    /// The user's autoplay setting.
    package let autoplay: AutoplaySetting
    /// The system's Reduce Motion setting.
    package let motion: MotionPreference
    /// Whether the cell is on screen.
    package let visibility: CellVisibility
    /// Whether the cell's window is key.
    package let window: WindowFocus
    /// Whether the app is active.
    package let app: AppActivity

    /// The conditions of one cell now.
    package init(
        autoplay: AutoplaySetting, motion: MotionPreference, visibility: CellVisibility, window: WindowFocus,
        app: AppActivity
    ) {
        self.autoplay = autoplay
        self.motion = motion
        self.visibility = visibility
        self.window = window
        self.app = app
    }
}

/// The "Autoplay animated images" setting.
package enum AutoplaySetting: Sendable, Hashable, CaseIterable {
    /// Animations play.
    case on
    /// Animations show their first frame.
    case off
}

/// The system's Reduce Motion accessibility setting.
package enum MotionPreference: Sendable, Hashable, CaseIterable {
    /// Reduce Motion is off.
    case full
    /// Reduce Motion is on.
    case reduced
}

/// Whether a cell is on screen.
package enum CellVisibility: Sendable, Hashable, CaseIterable {
    /// On screen.
    case visible
    /// Scrolled away or in a hidden view.
    case hidden
}

/// Whether a cell's window is the key window.
package enum WindowFocus: Sendable, Hashable, CaseIterable {
    /// Key.
    case key
    /// Not key.
    case notKey
}

/// Whether the app is the active app.
package enum AppActivity: Sendable, Hashable, CaseIterable {
    /// Active.
    case active
    /// Inactive or hidden.
    case inactive
}

/// What an animated cell shows.
package enum AnimationDecision: Sendable, Hashable {
    /// Advance frames, each for its delay.
    case play
    /// Stay on the frame shown now, with nothing over it, and go on from it later.
    case hold
    /// Show the first frame with the play circle.
    case still
}
