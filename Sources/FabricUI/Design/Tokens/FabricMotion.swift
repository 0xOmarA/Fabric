package import AppKit
package import QuartzCore

/// The motion tokens of DESIGN.md 2.10 and their Reduce Motion substitutes.
///
/// Under `MotionSetting.reduced` every move, scale and spring becomes an opacity fade of `quick`; the typing dots hold
/// still at 60 percent opacity; blur and dims appear without animation. `animation(for:property:options:)` applies that
/// rule, so a caller asks for the motion it means and gets what the setting allows.
///
/// ```swift
/// if let rise = FabricMotion.animation(for: .bubbleSpring, property: .position, options: options) {
///     layer.add(rise, forKey: rise.keyPath)
/// }
/// ```
nonisolated package enum MotionToken: String, CaseIterable, Sendable {
    /// Crossfades and status text changes: 0.15 s ease in ease out.
    case quick
    /// Panels, overlays and row inserts: 0.25 s ease in ease out (the `NSAnimationContext` default).
    case standard
    /// Send (rise from the composer) and receive (scale from 0.9 and fade): a spring of mass 1, stiffness 300, damping
    /// 25.
    case bubbleSpring
    /// The tapback badge's pop from scale 0.6: a spring of mass 1, stiffness 400, damping 18.
    case tapbackSpring
    /// The typing bubble's cycle: 1.2 s, three dots at phase 0, 0.2 and 0.4 s, opacity 0.35 to 1, scale 0.85 to 1.
    case typingCycle
    /// The reply overlay's content and the edit field: a 12 pt rise plus a fade over `standard`.
    case overlayRise
    /// The photo stack opening into the grid: `standard`, as a spring.
    case stackFan
    /// Call controls hide after 3 s of pointer idle, then fade over `standard`.
    case controlsHide

    /// The token's timing.
    package var timing: MotionTiming {
        switch self {
        case .quick: .curve(duration: 0.15)
        case .standard, .overlayRise, .controlsHide: .curve(duration: 0.25)
        case .bubbleSpring: .spring(SpringParameters(mass: 1, stiffness: 300, damping: 25))
        case .tapbackSpring: .spring(SpringParameters(mass: 1, stiffness: 400, damping: 18))
        case .stackFan: .spring(SpringParameters(mass: 1, stiffness: 300, damping: 25))
        case .typingCycle: .curve(duration: 1.2)
        }
    }
}

/// How a motion token runs.
nonisolated package enum MotionTiming: Sendable, Hashable {
    /// An ease-in-ease-out curve of a duration in seconds.
    case curve(duration: CFTimeInterval)
    /// A spring.
    case spring(SpringParameters)
}

/// A `CASpringAnimation`'s parameters.
nonisolated package struct SpringParameters: Sendable, Hashable {
    /// Mass.
    package let mass: CGFloat
    /// Stiffness.
    package let stiffness: CGFloat
    /// Damping.
    package let damping: CGFloat
}

/// The layer properties Fabric animates.
nonisolated package enum AnimatedProperty: String, Sendable, Hashable, CaseIterable {
    /// `opacity`.
    case opacity
    /// `position`.
    case position
    /// `transform.scale`.
    case scale = "transform.scale"
    /// `bounds`.
    case bounds

    /// Whether the property moves or resizes something (Reduce Motion replaces it with a fade).
    package var moves: Bool {
        switch self {
        case .opacity: false
        case .position, .scale, .bounds: true
        }
    }
}

/// Motion with the Reduce Motion rule applied.
nonisolated package enum FabricMotion {
    /// The timing of the typing bubble's dots under Reduce Motion: none; they hold still at this opacity.
    package static let reducedTypingOpacity: Float = 0.6

    /// The typing dots' phases in seconds.
    package static let typingPhases: [CFTimeInterval] = [0, 0.2, 0.4]

    /// The distance the overlay's content rises, in points.
    package static let overlayRiseDistance: CGFloat = 12

    /// The pointer idle time before call controls hide, in seconds.
    package static let controlsIdle: TimeInterval = 3

    /// The scale a received bubble grows from.
    package static let receiveFromScale: CGFloat = 0.9

    /// The scale a tapback badge pops from.
    package static let tapbackFromScale: CGFloat = 0.6

    /// An animation of `property` with `token`'s timing, or, under Reduce Motion, an opacity fade of `quick` when the
    /// property moves (the caller applies the end state of a move without animating it). The key path names the
    /// property actually animated, so a recorder sees only `opacity` keys under Reduce Motion (DESIGN.md 5.5).
    package static func animation(for token: MotionToken, property: AnimatedProperty, options: DisplayOptions) -> CABasicAnimation {
        if options.motion == .reduced, property.moves || token == .typingCycle {
            let fade = CABasicAnimation(keyPath: AnimatedProperty.opacity.rawValue)
            fade.duration = duration(of: .quick)
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return fade
        }
        switch token.timing {
        case .curve(let duration):
            let animation = CABasicAnimation(keyPath: property.rawValue)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return animation
        case .spring(let parameters):
            let spring = CASpringAnimation(keyPath: property.rawValue)
            spring.mass = parameters.mass
            spring.stiffness = parameters.stiffness
            spring.damping = parameters.damping
            spring.duration = spring.settlingDuration
            return spring
        }
    }

    /// The duration of a curve token, or a spring's settling time.
    package static func duration(of token: MotionToken) -> CFTimeInterval {
        switch token.timing {
        case .curve(let duration):
            return duration
        case .spring(let parameters):
            let spring = CASpringAnimation()
            spring.mass = parameters.mass
            spring.stiffness = parameters.stiffness
            spring.damping = parameters.damping
            return spring.settlingDuration
        }
    }
}
