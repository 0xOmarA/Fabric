package import AppKit

/// C32's compact title, optional space topic and native list header controls.
package enum SidebarHeaderLayout {
    /// The measured Unread switch on the DM title line.
    nonisolated package static let switchSize = CGSize(width: 27, height: 17)
    /// The switch's single circular mark.
    nonisolated package static let switchKnob: CGFloat = 11
    /// Between glyph controls, as Slack's sidebar header buttons.
    private nonisolated static let buttonGap: CGFloat = 6
    /// Between the DMs switch and the closest glyph control.
    private nonisolated static let switchToButton: CGFloat = 12
    /// Between Unread and its switch.
    private nonisolated static let captionGap: CGFloat = 7
    /// The native label's leading padding.
    private nonisolated static let labelPadding: CGFloat = 2
    /// Between the end of the name's cell and the chevron, as Slack's caret follows its workspace name.
    private nonisolated static let chevronGap: CGFloat = 5.5
    /// Keeps the name and its menu affordance apart from adjacent commands.
    private nonisolated static let titleClearance: CGFloat = 8
    /// The menu hit rectangle extends around both its name and chevron.
    private nonisolated static let menuPadding: CGFloat = 4
    /// The topic's baseline below the name.
    private nonisolated static let topicBaseline: CGFloat = 20
    /// The space at the trailing edge of a space topic.
    private nonisolated static let topicTrailing: CGFloat = 12

    /// The app supplies the sidebar's measured edges, baseline and control size.
    nonisolated package struct Metrics {
        /// The title's leading edge.
        let leading: CGFloat
        /// The controls' trailing edge.
        let trailing: CGFloat
        /// The name's baseline.
        let baseline: CGFloat
        /// The standard glyph control's size.
        let button: CGSize

        /// The four measured inputs shared by Home and DMs.
        package init(leading: CGFloat, trailing: CGFloat, baseline: CGFloat, button: CGSize) {
            self.leading = leading
            self.trailing = trailing
            self.baseline = baseline
            self.button = button
        }
    }

    /// The measured title and companion typography.
    package struct Style {
        /// Font, weight and ink for the name.
        let title: [NSAttributedString.Key: Any]
        /// The topic's resolved font and ink.
        let topic: (NSFont, NSColor)
        /// The Unread caption's resolved font and ink.
        let unread: (NSFont, NSColor)
        /// The glyph following a home or space name.
        let chevron: (NSImage?, NSColor)

        /// The caller supplies the design roles for the current appearance.
        package init(title: [NSAttributedString.Key: Any], topic: (NSFont, NSColor), unread: (NSFont, NSColor), chevron: (NSImage?, NSColor)) {
            self.title = title
            self.topic = topic
            self.unread = unread
            self.chevron = chevron
        }

        /// Formats the full and compact title in the same typeface and ink.
        package func formattedTitle(_ words: String) -> NSAttributedString {
            NSAttributedString(string: words, attributes: title)
        }

        /// Applies the same typography to the header's native labels in every scope.
        package func apply(title words: NSAttributedString, name: NSTextField, topic topicField: NSTextField, unread caption: NSTextField, chevron image: NSImageView) {
            name.attributedStringValue = words
            topicField.font = topic.0
            topicField.textColor = topic.1
            caption.font = unread.0
            caption.textColor = unread.1
            image.image = chevron.0
            image.contentTintColor = chevron.1
        }
    }

    /// A label's natural measure and its font's baseline offset.
    nonisolated package struct Label {
        /// Width and height of the native label.
        let size: CGSize
        /// The ascender from the label's final font.
        let ascent: CGFloat

        /// The text cell supplies the same measure it draws.
        package init(size: CGSize, ascent: CGFloat) {
            self.size = size
            self.ascent = ascent
        }
    }

    /// Frames of the optional Unread caption and switch.
    nonisolated package struct Toggle {
        /// The words before the switch.
        package let caption: CGRect
        /// The native action's full bounds.
        package let control: CGRect
    }

    /// The title line, the second line and the actual native action regions.
    nonisolated package struct Frames {
        /// The primary words.
        package let name: CGRect
        /// Whether the short title fits in the space left by the controls.
        package let usesCompactName: Bool
        /// Whether the displayed title exhausted its width before the commands.
        package let truncated: Bool
        /// The space's second line.
        package let topic: CGRect
        /// The arrow at a menu title's trailing edge.
        package let chevron: CGRect?
        /// The full scope menu target, including its label and arrow.
        package let menu: CGRect?
        /// Visible glyph controls from trailing edge to leading edge.
        package let buttons: [CGRect]
        /// The DMs Unread filter.
        package let unread: Toggle?
    }

    /// Measures with the native cell that will draw the title.
    package static func measureName(_ text: NSAttributedString, in field: NSTextField, ascent: CGFloat) -> Label {
        field.attributedStringValue = text
        field.sizeToFit()
        return Label(size: field.frame.size, ascent: ascent)
    }

    /// Measures the header in leading-to-trailing coordinates before the host mirrors its native views.
    nonisolated package static func frames(
        width: CGFloat, metrics: Metrics, name: Label, compactName: Label? = nil, topic: Label, buttons count: Int,
        chevron: CGSize?, unread: (caption: CGSize, control: CGSize)?, unreadRowCentre: CGFloat? = nil
    ) -> Frames {
        let top = (metrics.baseline - name.ascent).rounded()
        let centre = top + name.size.height / 2
        let buttonTop = (centre - metrics.button.height / 2).rounded()
        var edge = width - metrics.trailing
        var occupied = edge
        var buttons: [CGRect] = []
        for _ in 0..<count {
            let frame = CGRect(x: edge - metrics.button.width, y: buttonTop, width: metrics.button.width, height: metrics.button.height)
            buttons.append(frame)
            occupied = frame.minX
            edge = occupied - buttonGap
        }
        let toggle = unread.map { item in
            if let unreadRowCentre {
                let caption = CGRect(x: metrics.leading - labelPadding, y: (unreadRowCentre - item.caption.height / 2).rounded(),
                                     width: item.caption.width, height: item.caption.height)
                let control = CGRect(x: caption.maxX + captionGap - labelPadding, y: (unreadRowCentre - item.control.height / 2).rounded(),
                                     width: item.control.width, height: item.control.height)
                return Toggle(caption: caption, control: control)
            }
            let x = edge - (switchToButton - buttonGap) - item.control.width
            let control = CGRect(x: x, y: (centre - item.control.height / 2).rounded(), width: item.control.width, height: item.control.height)
            let caption = CGRect(x: x - captionGap - (item.caption.width - labelPadding), y: (centre - item.caption.height / 2).rounded(),
                                 width: item.caption.width, height: item.caption.height)
            return Toggle(caption: caption, control: control)
        }
        let textEnd = unreadRowCentre == nil ? toggle?.caption.minX ?? occupied : occupied
        let reserve = chevron.map { $0.width + chevronGap } ?? 0
        let textStart = metrics.leading - labelPadding
        let maximum = max(textEnd - titleClearance - textStart - reserve, 0)
        let fittingName: Label? = if let compactName, name.size.width > maximum, compactName.size.width <= maximum {
            compactName
        } else {
            nil
        }
        let shownName = fittingName ?? name
        let nameFrame = CGRect(
            x: textStart, y: (metrics.baseline - shownName.ascent).rounded(),
            width: min(shownName.size.width, maximum), height: shownName.size.height)
        let arrow = chevron.map { size in
            CGRect(x: nameFrame.maxX + chevronGap, y: (centre - size.height / 2).rounded(), width: size.width, height: size.height)
        }
        let menu = arrow.map { frame in
            CGRect(x: metrics.leading - menuPadding, y: buttonTop, width: frame.maxX + 2 * menuPadding - metrics.leading, height: metrics.button.height)
        }
        let topicFrame = CGRect(x: metrics.leading - labelPadding, y: (metrics.baseline + topicBaseline - topic.ascent).rounded(),
                                width: min(topic.size.width, max(width - metrics.leading - topicTrailing, 0)), height: topic.size.height)
        return Frames(name: nameFrame, usesCompactName: fittingName != nil, truncated: shownName.size.width > maximum,
                      topic: topicFrame, chevron: arrow, menu: menu, buttons: buttons, unread: toggle)
    }

    /// The two header buttons share the same rounded hover surface and its keyboard outline.
    package static func applyHover(to view: NSView, hovered: Bool, fill: NSColor, radius: CGFloat) {
        view.layer?.cornerRadius = radius
        view.layer?.backgroundColor = hovered ? fill.cgColor : nil
    }

    /// Draws the rounded hover surface's exact outline for AppKit's emphasis.
    package static func fillFocusMask(in frame: CGRect, radius: CGFloat) {
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    }

    /// The knob is inset equally from the track's top and its current end.
    nonisolated package static func switchKnobFrame(in bounds: CGRect, isOn: Bool) -> CGRect {
        let inset = (bounds.height - switchKnob) / 2
        let x = isOn ? bounds.maxX - inset - switchKnob : bounds.minX + inset
        return CGRect(x: x, y: bounds.minY + inset, width: switchKnob, height: switchKnob)
    }

    /// The compose icon's greater point size matches the reference glyph's wider ink.
    nonisolated package static func glyphSize(compose: Bool) -> CGFloat {
        compose ? 18.5 : 15
    }

    /// Paints the sidebar switch without changing its native keyboard or activation behavior.
    package static func drawSwitch(
        in bounds: CGRect, knob: CGRect, isOn: Bool, off: NSColor, track: NSColor, onKnob: NSColor, pressed: Bool = false
    ) {
        if isOn {
            track.setFill()
            fillFocusMask(in: bounds, radius: bounds.height / 2)
            onKnob.setFill()
        } else {
            off.setStroke()
            let inside = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: inside, xRadius: inside.height / 2, yRadius: inside.height / 2)
            path.lineWidth = 1
            path.stroke()
            off.setFill()
        }
        // Held, the knob stretches toward the middle as a macOS switch's does (B-129); it moves on release.
        let shown = pressed ? pressedKnob(knob, isOn: isOn) : knob
        NSBezierPath(roundedRect: shown, xRadius: shown.height / 2, yRadius: shown.height / 2).fill()
    }

    /// How far a held switch's knob stretches toward the middle.
    package static let pressedKnobStretch: CGFloat = 3

    /// The knob of a held switch: `knob` stretched toward the middle by `pressedKnobStretch`.
    package static func pressedKnob(_ knob: CGRect, isOn: Bool) -> CGRect {
        let stretch = pressedKnobStretch
        return CGRect(x: isOn ? knob.minX - stretch : knob.minX, y: knob.minY, width: knob.width + stretch, height: knob.height)
    }
}
