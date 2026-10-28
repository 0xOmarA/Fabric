package import AppKit

/// The sent-bubble gradient of DESIGN.md revision 2, 2.7 (D2; revision 3 retires it, W14.16): the colour of an own
/// bubble depends on where it sits in the transcript's visible rect, from the top stop at the top to the bottom stop
/// at the composer.
///
/// ```
/// t = gradientSpan × clamp(y / visibleHeight, 0, 1)      gradientSpan = 0.6 dark, 1.0 light
/// colour = top + (bottom − top) × t                       component-wise in sRGB
/// ```
///
/// Under Increase Contrast the high-contrast stops apply; Reduce Transparency changes nothing. The transcript recolours
/// the visible sent bubbles once per frame while it scrolls (W14.5) with `stops(frameMinY:frameMaxY:visibleTop:...)`.
///
/// ```swift
/// let stops = BubblePalette.stops(frameMinY: frame.minY, frameMaxY: frame.maxY, visibleTop: rect.minY,
///                                 visibleHeight: rect.height, kind: .sent, appearance: .dark)
/// gradientLayer.colors = [stops.top.color.cgColor, stops.bottom.color.cgColor]
/// ```
nonisolated package enum BubblePalette {
    /// The colour of a point `y` points below the top of the visible transcript of height `visibleHeight`.
    package static func fill(at y: CGFloat, visibleHeight: CGFloat, kind: OwnBubbleKind, appearance: DesignAppearance) -> SRGBValue {
        let top = FabricColor.resolved(kind.topRole, in: appearance)
        let bottom = FabricColor.resolved(kind.bottomRole, in: appearance)
        return top.mixed(toward: bottom, by: position(of: y, visibleHeight: visibleHeight, appearance: appearance))
    }

    /// The gradient's parameter `t` at `y`: the span times the clamped fraction of the visible height.
    package static func position(of y: CGFloat, visibleHeight: CGFloat, appearance: DesignAppearance) -> CGFloat {
        guard visibleHeight > 0 else {
            return 0
        }
        return gradientSpan(appearance) * min(1, max(0, y / visibleHeight))
    }

    /// How much of the gradient the visible transcript spans: 0.6 in dark [M 09, 10a], 1.0 in light (owner decision 5).
    package static func gradientSpan(_ appearance: DesignAppearance) -> CGFloat {
        appearance.isDark ? darkSpan : lightSpan
    }

    /// The measured span in dark appearances.
    package static let darkSpan: CGFloat = 0.6
    /// The span in light appearances, so the bottom reaches system blue at the composer.
    package static let lightSpan: CGFloat = 1.0

    /// The two colours of a bubble whose frame runs from `frameMinY` to `frameMaxY` in the document view, with the
    /// visible rect starting at `visibleTop` (flipped document coordinates).
    package static func stops(
        frameMinY: CGFloat, frameMaxY: CGFloat, visibleTop: CGFloat, visibleHeight: CGFloat, kind: OwnBubbleKind,
        appearance: DesignAppearance
    ) -> BubbleStops {
        BubbleStops(
            top: fill(at: frameMinY - visibleTop, visibleHeight: visibleHeight, kind: kind, appearance: appearance),
            bottom: fill(at: frameMaxY - visibleTop, visibleHeight: visibleHeight, kind: kind, appearance: appearance))
    }
}

/// The two gradient stops one bubble's fill layer takes.
nonisolated package struct BubbleStops: Sendable, Hashable {
    /// The colour at the bubble's top edge.
    package let top: SRGBValue
    /// The colour at the bubble's bottom edge.
    package let bottom: SRGBValue

    /// Stops of `top` and `bottom`.
    package init(top: SRGBValue, bottom: SRGBValue) {
        self.top = top
        self.bottom = bottom
    }
}

/// Which gradient an own bubble takes.
nonisolated package enum OwnBubbleKind: Sendable, Hashable, CaseIterable {
    /// Blue, in an end-to-end encrypted room.
    case sent
    /// Green, in a room without end-to-end encryption [D3].
    case plain

    /// The role of the top stop.
    package var topRole: ColourRole {
        switch self {
        case .sent: .bubbleSentTop
        case .plain: .bubblePlainTop
        }
    }

    /// The role of the bottom stop.
    package var bottomRole: ColourRole {
        switch self {
        case .sent: .bubbleSentBottom
        case .plain: .bubblePlainBottom
        }
    }
}
