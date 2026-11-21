/// Whether an animated image advances, waits for its viewport, or shows its first frame with Play.
package enum AnimationPolicy {
    /// The autoplay decision for the current settings and visibility.
    package static func decide(_ conditions: AnimationConditions) -> AnimationDecision {
        switch (conditions.autoplay, conditions.visibility) {
        case (.off, _): .still
        case (.on, .visible): .play
        case (.on, .hidden): .hold
        }
    }
}

/// Everything automatic playback needs to know about one tile.
package struct AnimationConditions: Sendable, Hashable {
    /// The effective autoplay setting.
    package let autoplay: AutoplaySetting
    /// Whether the tile and its window can be seen.
    package let visibility: CellVisibility

    /// The conditions of one cell now.
    package init(autoplay: AutoplaySetting, visibility: CellVisibility) {
        self.autoplay = autoplay
        self.visibility = visibility
    }
}

/// The "Autoplay animated images" setting.
package enum AutoplaySetting: Sendable, Hashable, CaseIterable {
    /// Animations play.
    case on
    /// Animations show their first frame.
    case off
}

/// Whether a cell is on screen.
package enum CellVisibility: Sendable, Hashable, CaseIterable {
    /// On screen.
    case visible
    /// Scrolled away or in a hidden view.
    case hidden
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
