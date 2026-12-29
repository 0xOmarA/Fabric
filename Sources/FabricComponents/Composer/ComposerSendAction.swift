public import AppKit

/// The native Send action follows the editor's sendability and waits for a key window on first click.
open class ComposerSendAction: ContentButtonView {
    package enum Emphasis { case idle, secondary, primary }

    /// Resolves the app's idle and ready palettes in the current appearance; the face state is hover or press only while
    /// the draft can be sent, so the gray idle face never reacts (B-112, B-121).
    private let palette: (NSAppearance, Emphasis, ButtonFaceState) -> ContentButtonColours

    /// The editor currently has content that can be sent.
    package var isTinted = false {
        didSet {
            if isTinted != oldValue { refresh() }
        }
    }

    /// A sendable draft in another editor stays available without looking like the default action.
    package var isPrimary = true {
        didSet {
            if isPrimary != oldValue, isTinted { refresh() }
        }
    }

    /// Puts the Send control on the shared native content button.
    package init(image: NSImage?, label: String, titleFont: NSFont? = nil, palette: @escaping (NSAppearance, Emphasis, ButtonFaceState) -> ContentButtonColours) {
        self.palette = palette
        super.init(
            titleFont.map { .title(label, $0) } ?? .icon(image, label),
            metrics: ContentButtonMetrics(
                height: ComposerToolbarMetrics.sendSize.height, radius: ComposerToolbarMetrics.sendRadius,
                padding: titleFont == nil ? 0 : 10, outlineWidth: 0, fixedWidth: titleFont == nil ? ComposerToolbarMetrics.sendSize.width : nil),
            reach: .shared,
            palette: ContentButtonPalette { appearance, _, _ in
                palette(appearance, .idle, .rest)
            }
        )
        setButtonType(.momentaryChange)
        refresh()
    }

    /// The Send control is installed in code.
    public required init?(coder: NSCoder) { nil }

    /// The activation click never sends to the conversation.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Native accessibility answers whether Send was available at press time, before the action empties the editor.
    /// The send runs on the next turn of the main queue: sending empties the editor and turns Send off, and AppKit
    /// reads the element again before it answers the assistive client, so a send inside the press was answered as
    /// unsupported (AXError -25205) although the message went out (row B30, 2026-11-23).
    override public func accessibilityPerformPress() -> Bool {
        guard isEnabled, isAccessibilityEnabled() else { return false }
        DispatchQueue.main.async { [weak self] in
            self?.performClick(nil)
        }
        return true
    }

    /// Applies the same sendability to the painted state and accessibility.
    private func refresh() {
        let tinted = isTinted
        let primary = isPrimary
        let palette = palette
        setAccessibilityEnabled(tinted)
        setColours { appearance, state, _ in
            let emphasis: Emphasis = !tinted ? .idle : primary || state != .rest ? .primary : .secondary
            return palette(appearance, emphasis, tinted ? state : .rest)
        }
    }
}
