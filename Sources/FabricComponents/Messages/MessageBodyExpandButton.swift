package import AppKit

/// The native C41 link at the end of a folded message.
package final class MessageBodyExpandButton: ActionButtonView {
    /// The link's native typography and ink.
    private var presentation: LinkButtonPresentation?
    /// The pointer press, which cannot return after it has left the target.
    private var press = ClickRelease()

    /// A local link; the transcript supplies the localized title and its action.
    package init() {
        super.init(frame: .zero)
        activatesFocusedReturn = true
    }

    /// The row supplies its settings in code.
    package required init?(coder: NSCoder) { nil }

    /// Sets the title and settings while the row reuses its native target.
    package func show(_ title: String, font: NSFont, ink: @escaping @MainActor () -> NSColor) {
        if let presentation, presentation.titleFont == font, self.title == title {
            return
        }
        let link = LinkButtonPresentation(font: font, showsUnderlineAtRest: true, ink: ink)
        link.install(on: self, title: title, reach: .local)
        setAccessibilityLabel(title)
        cell?.setAccessibilityLabel(title)
        presentation = link
    }

    /// The body uses the actual available title width.
    package override var intrinsicContentSize: NSSize {
        presentation?.intrinsicSize(for: self) ?? super.intrinsicContentSize
    }

    /// The title follows the view's appearance without replacing the button.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        presentation?.refresh(self)
    }

    /// A reused message row drops any press made against the previous message.
    package func cancelPress() {
        press.press(inside: false)
        highlight(false)
    }

    /// The pointing hand applies over the link that can be pressed.
    package override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    /// The press has an immediate native highlight.
    package override func mouseDown(with event: NSEvent) {
        press.press(inside: reaches(event))
        highlight(press.pressed)
    }

    /// Leaving the link cancels this press, even if the pointer comes back.
    package override func mouseDragged(with event: NSEvent) {
        if press.pressed, !reaches(event) {
            press.press(inside: false)
            highlight(false)
        }
    }

    /// A completed press invokes the same target as the keyboard and VoiceOver.
    package override func mouseUp(with event: NSEvent) {
        let activate = press.release(inside: reaches(event))
        highlight(false)
        if activate { performClick(nil) }
    }

    /// Only the measured link target accepts the pointer.
    private func reaches(_ event: NSEvent) -> Bool {
        isEnabled && !isHidden && bounds.contains(convert(event.locationInWindow, from: nil))
    }
}
