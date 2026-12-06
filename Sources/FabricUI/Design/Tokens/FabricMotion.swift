package import AppKit
internal import FabricComponents
package import QuartzCore

/// The motion tokens of DESIGN.md 2.10. The raw value is the token's name in the table, so the token test finds each
/// row by it. Durations and delays are values the injected clock advances by in tests; nothing waits on real time.
nonisolated package enum MotionToken: String, CaseIterable, Sendable {
    /// 0.15 s ease out: crossfades, hover fills, the hover bar's materialise, jump pills, marks, chevrons.
    case quick
    /// 0.25 s ease out: the right card sliding in, the composer's growth, the list pane collapsing, row inserts.
    case standard
    /// 0.15 s ease out from scale 0.9: a new reaction pill.
    case reactionAdd
    /// 1.2 s: the typing dots' cycle.
    case typingCycle
    /// 1 s: the jump flash fades to its resting tint.
    case jumpFlash
    /// 1.5 s: the sticky date pill stays this long after scrolling stops.
    case datePillLinger
    /// 1 s: the New line waits this long after it has scrolled past.
    case newLineLinger
    /// 0.1 s: the hover bar goes this long after the pointer leaves.
    case hoverBarLinger
    /// 0.15 s: Slack's tooltip shows this long after the pointer stops over its control.
    case tooltipDelay
    /// 1 s: Slack's tooltip over a message's time shows this long after the pointer stops on it.
    case timeTooltipDelay
    /// 0.5 s: Slack's peek card beside a rail tab shows this long after the pointer comes onto the tab.
    case railPeekDelay
    /// 0.15 s: nothing is drawn, then skeletons.
    case loadingDelay
    /// 0.5 s: a thread opened beside the conversation waits at most this long for the replies its root counts, then
    /// shows what it has.
    case threadRepliesWait
    /// 2 s: a send waits this long before its row shows "Sending…".
    case pendingDelay
    /// 3 s: the offline health line appears this long after the condition starts.
    case offlineDelay
    /// 3 s of pointer idle, then the call controls fade over `standard`.
    case controlsHide

    /// The token's duration or delay in seconds, as the table states it.
    package var seconds: CFTimeInterval {
        switch self {
        case .quick, .reactionAdd, .loadingDelay, .tooltipDelay: 0.15
        case .standard: 0.25
        case .typingCycle: 1.2
        case .jumpFlash, .newLineLinger, .timeTooltipDelay: 1
        case .datePillLinger: 1.5
        case .hoverBarLinger: 0.1
        case .threadRepliesWait, .railPeekDelay: 0.5
        case .pendingDelay: 2
        case .offlineDelay, .controlsHide: 3
        }
    }

    /// The token as a `Duration`, for the injected clock.
    package var duration: Duration {
        .milliseconds(Int((seconds * 1000).rounded()))
    }

    /// Whether the token times an animation (eased) rather than a delay.
    package var isAnimation: Bool {
        switch self {
        case .quick, .standard, .reactionAdd, .typingCycle, .jumpFlash: true
        case .datePillLinger, .newLineLinger, .hoverBarLinger, .tooltipDelay, .timeTooltipDelay, .railPeekDelay, .loadingDelay, .threadRepliesWait, .pendingDelay, .offlineDelay,
            .controlsHide:
            false
        }
    }
}

/// The layer properties Fabric animates; `MotionRecorder` reads them back as animation keys.
nonisolated package enum AnimatedProperty: String, Sendable, Hashable, CaseIterable {
    /// Opacity, the one property Reduce Motion keeps.
    case opacity
    /// Position.
    case position
    /// Scale.
    case scale = "transform.scale"
    /// Bounds.
    case bounds

    /// Whether animating the property moves, scales or resizes something, which Reduce Motion replaces with a fade.
    package var moves: Bool {
        switch self {
        case .opacity: false
        case .position, .scale, .bounds: true
        }
    }
}

/// Animations built from the tokens, with Reduce Motion's substitutes (2.10's rules).
///
/// ```swift
/// layer.add(FabricMotion.animation(for: .standard, property: .position, options: options), forKey: "position")
/// ```
nonisolated package enum FabricMotion {
    /// The typing dots' phases within the cycle (2.10 `typingCycle`).
    package static let typingPhases: [CFTimeInterval] = [0, 0.2, 0.4]
    /// The typing dots' opacity range.
    package static let typingOpacity: ClosedRange<Float> = 0.35...1
    /// The typing dots' opacity while they hold still under Reduce Motion.
    package static let reducedTypingOpacity: Float = 0.6
    /// The scale a new reaction pill starts from.
    package static let reactionFromScale: CGFloat = ReactionPillView.startScale

    /// The animation of `property` timed by `token`, or a fade over `quick` under Reduce Motion when it moves.
    package static func animation(for token: MotionToken, property: AnimatedProperty, options: DisplayOptions) -> CABasicAnimation {
        if options.motion == .reduced, property.moves || token == .typingCycle {
            let fade = CABasicAnimation(keyPath: AnimatedProperty.opacity.rawValue)
            fade.duration = MotionToken.quick.seconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            return fade
        }
        let animation = CABasicAnimation(keyPath: property.rawValue)
        animation.duration = token.seconds
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return animation
    }
}

/// The tooltip delay of the whole app: Slack's tooltip card (`Tooltips`) shows `MotionToken.tooltipDelay` after the
/// pointer stops over its control. AppKit's own tooltip, which the card replaces, is put off for good in the process's
/// registration defaults, which AppKit reads and nothing writes to the person's preferences.
nonisolated package enum TooltipDelay {
    /// AppKit's default that holds the initial tooltip delay, in milliseconds.
    package static let defaultsKey = "NSInitialToolTipDelay"

    /// The delay in milliseconds: `MotionToken.tooltipDelay`.
    package static var milliseconds: Int {
        Int((MotionToken.tooltipDelay.seconds * 1000).rounded())
    }

    /// AppKit's delay: long enough that its tooltip never shows beside the card.
    package static let nativeMilliseconds = 100_000_000

    /// Registers AppKit's delay in `defaults`' registration domain (the app's standard defaults at start-up).
    package static func register(in defaults: UserDefaults) {
        defaults.register(defaults: [defaultsKey: nativeMilliseconds])
    }
}
