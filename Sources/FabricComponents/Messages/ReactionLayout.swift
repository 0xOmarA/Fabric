package import AppKit

/// The capsule and gaps of a reaction strip, measured in DESIGN C49 and SM35.
nonisolated package struct ReactionLayoutMetrics {
    /// The height of each capsule.
    package let height: CGFloat
    /// The reserved width of the Add Reaction capsule.
    package let addWidth: CGFloat
    /// The gap between capsules and between wrapped lines.
    package let gap: CGFloat
    /// The inset on either side of the emoji and count.
    package let padding: CGFloat
    /// The fixed box a single emoji is centred in, as Slack's emoji image; nil measures the key.
    package let emojiSlot: CGFloat?

    /// Supplies the measured values for the host's text scale.
    package init(height: CGFloat, addWidth: CGFloat, gap: CGFloat, padding: CGFloat, emojiSlot: CGFloat? = nil) {
        self.height = height
        self.addWidth = addWidth
        self.gap = gap
        self.padding = padding
        self.emojiSlot = emojiSlot
    }
}

/// The two labels in a reaction pill.
nonisolated package struct ReactionLabel: Sendable, Equatable {
    /// The complete reaction key, including text reactions from the server.
    package let emoji: String
    /// The visible count.
    package let count: String
    /// Whether the account's own reaction is among them, which draws the count in the own face.
    package let own: Bool

    /// The labels used by measurement and drawing.
    package init(emoji: String, count: String, own: Bool = false) {
        self.emoji = emoji
        self.count = count
        self.own = own
    }
}

/// The measured reaction strip from its top-leading corner.
nonisolated package struct ReactionLayout: Equatable {
    /// C49's fixed gap between an emoji and its count.
    private static let countGap: CGFloat = 4

    /// One capsule and its labels, whose origins are relative to the capsule.
    nonisolated package struct Pill: Equatable {
        /// The capsule frame within the strip.
        package let frame: CGRect
        /// The origin of the emoji within the capsule.
        package let emojiOrigin: CGPoint
        /// The one-line clipping slot when the key exceeds the space left after its count.
        package let emojiClip: CGRect?
        /// The origin of the count within the capsule.
        package let countOrigin: CGPoint
        /// The labels whose sizes produced these frames.
        package let label: ReactionLabel
        /// The exact font used to measure and draw the emoji.
        let emojiFont: NSFont
        /// The exact font used to measure and draw the count.
        package let countFont: NSFont
    }

    /// The measured column used to wrap and mirror the strip.
    package let width: CGFloat
    /// The capsules in order.
    package let pills: [Pill]
    /// The Add Reaction slot, reserved even if its control is hidden.
    package let addSlot: CGRect?
    /// The height the strip reserves in the message row.
    package var height: CGFloat { addSlot?.maxY ?? 0 }

    /// Measures labels and reserves all capsule positions.
    package init(
        labels: [ReactionLabel], width: CGFloat, metrics: ReactionLayoutMetrics, emojiFont: NSFont, countFont: NSFont, ownCountFont: NSFont? = nil
    ) {
        self.width = width
        guard !labels.isEmpty else {
            pills = []
            addSlot = nil
            return
        }
        var origin = CGPoint.zero
        var measured: [Pill] = []
        measured.reserveCapacity(labels.count)
        for label in labels {
            let labelCountFont = label.own ? ownCountFont ?? countFont : countFont
            let emoji = NSAttributedString(string: label.emoji, attributes: [.font: emojiFont]).size()
            let count = NSAttributedString(string: label.count, attributes: [.font: labelCountFont]).size()
            // A single emoji takes the slot whatever its glyph's advance; a text key keeps its measured width.
            var slot: CGFloat?
            if let box = metrics.emojiSlot, emoji.width <= box + 4 {
                slot = box
            }
            let keyWidth = slot ?? emoji.width
            let centring = slot.map(Self.half(of: emoji.width)) ?? 0
            let availableForEmoji = max(width - metrics.padding * 2 - Self.countGap - count.width, 0)
            let emojiWidth = min(keyWidth, availableForEmoji)
            let countX = metrics.padding + emojiWidth + Self.countGap
            let advance = min(ceil(countX + count.width + metrics.padding), width)
            let frame = Self.place(advance, within: width, metrics: metrics, origin: &origin)
            let emojiOrigin = CGPoint(x: metrics.padding + centring, y: (metrics.height - emoji.height) / 2)
            let clip = keyWidth > emojiWidth ? CGRect(origin: emojiOrigin, size: CGSize(width: emojiWidth, height: ceil(emoji.height) + 1)) : nil
            measured.append(Pill(
                frame: frame, emojiOrigin: emojiOrigin, emojiClip: clip, countOrigin: CGPoint(x: countX, y: (metrics.height - count.height) / 2),
                label: label, emojiFont: emojiFont, countFont: labelCountFont))
        }
        pills = measured
        addSlot = Self.place(min(metrics.addWidth, width), within: width, metrics: metrics, origin: &origin)
    }

    /// Half the room a slot leaves round a glyph of `width`.
    private static func half(of width: CGFloat) -> (CGFloat) -> CGFloat {
        { slot in (slot - width) / 2 }
    }

    /// Places a capsule, starting a line when it would exceed the available column.
    private static func place(_ advance: CGFloat, within width: CGFloat, metrics: ReactionLayoutMetrics, origin: inout CGPoint) -> CGRect {
        if origin.x > 0, origin.x + advance > width {
            origin.x = 0
            origin.y += metrics.height + metrics.gap
        }
        let frame = CGRect(origin: origin, size: CGSize(width: advance, height: metrics.height))
        origin.x += advance + metrics.gap
        return frame
    }

    /// Places a measured capsule in the visual reading direction of the strip.
    package func frame(_ frame: CGRect, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        guard direction == .rightToLeft else {
            return frame
        }
        return CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }
}
