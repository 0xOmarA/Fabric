package import AppKit
package import SwiftUI

/// The transcript pane's text-only empty state (DESIGN.md C21, [M 44]): centred, a title in `emptyTitle` (26 bold,
/// secondary), one or two lines of `emptyBody`, then at most two small push buttons, a destructive one with red text.
/// Used for No Conversation Selected and every other transcript-pane empty state.
///
/// ```swift
/// let empty = TextOnlyEmptyStateView(title: title, body: body, buttons: [])
/// pane.addSubview(empty)
/// ```
package final class TextOnlyEmptyStateView: NSView {
    /// The title.
    package let titleField: NSTextField
    /// The body, when there is one.
    package let bodyField: NSTextField?
    /// The buttons, at most two.
    package let buttonViews: [NSButton]
    /// The buttons' actions, by index.
    private let actions: [() -> Void]

    /// The most buttons an empty state shows.
    package static let maximumButtons = 2
    /// The space between the title and the body, and between the body and the buttons.
    package static let gap: CGFloat = 8
    /// The widest the text column grows.
    package static let maximumTextWidth: CGFloat = 420

    /// An empty state with `title`, an optional `body` and up to two buttons (more are ignored).
    package init(title: String, body: String?, buttons: [CardButton]) {
        titleField = NSTextField(labelWithString: title)
        bodyField = body.map(NSTextField.init(wrappingLabelWithString:))
        let shown = Array(buttons.prefix(Self.maximumButtons))
        buttonViews = shown.map { button in
            let view = NSButton(title: button.title, target: nil, action: nil)
            view.bezelStyle = .push
            view.controlSize = .small
            if button.role == .destructive {
                view.hasDestructiveAction = true
                view.attributedTitle = NSAttributedString(
                    string: button.title,
                    attributes: [.foregroundColor: FabricColor.color(.failure), .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)])
            }
            return view
        }
        actions = shown.map(\.action)
        super.init(frame: CGRect(x: 0, y: 0, width: 480, height: 200))
        titleField.font = FabricFont.font(.emptyTitle)
        titleField.textColor = FabricColor.color(.secondaryLabel)
        titleField.alignment = .center
        bodyField?.font = FabricFont.font(.emptyBody)
        bodyField?.textColor = FabricColor.color(.secondaryLabel)
        bodyField?.alignment = .center
        bodyField?.maximumNumberOfLines = 2
        addSubview(titleField)
        if let bodyField {
            addSubview(bodyField)
        }
        for (index, view) in buttonViews.enumerated() {
            view.tag = index
            view.target = self
            view.action = #selector(press(_:))
            addSubview(view)
        }
    }

    /// Empty states are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Centres the column in the view.
    override package func layout() {
        super.layout()
        let width = min(bounds.width - 40, Self.maximumTextWidth)
        bodyField?.preferredMaxLayoutWidth = width
        let titleSize = titleField.fittingSize
        let bodySize = bodyField?.fittingSize ?? .zero
        let buttonSizes = buttonViews.map(\.fittingSize)
        let buttonsWidth = buttonSizes.map(\.width).reduce(0, +) + CGFloat(max(0, buttonSizes.count &- 1)) * Self.gap
        let buttonsHeight = buttonSizes.map(\.height).max() ?? 0
        let total = titleSize.height + (bodyField == nil ? 0 : Self.gap + bodySize.height) + (buttonViews.isEmpty ? 0 : Self.gap * 2 + buttonsHeight)
        var top = (bounds.height + total) / 2
        titleField.frame = CGRect(x: (bounds.width - titleSize.width) / 2, y: top - titleSize.height, width: titleSize.width, height: titleSize.height)
        top -= titleSize.height
        if let bodyField {
            top -= Self.gap
            bodyField.frame = CGRect(x: (bounds.width - width) / 2, y: top - bodySize.height, width: width, height: bodySize.height)
            top -= bodySize.height
        }
        top -= Self.gap * 2
        var x = (bounds.width - buttonsWidth) / 2
        for (view, size) in zip(buttonViews, buttonSizes) {
            view.frame = CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
            x += size.width + Self.gap
        }
    }

    /// Runs the action of the pressed button.
    @objc private func press(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else {
            return
        }
        actions[sender.tag]()
    }
}

/// What a sidebar empty state shows (DESIGN.md C21, [M 40]).
package enum UnavailableContent {
    /// A search with no results: the system's "No Results" and "Check the spelling or try a new search.".
    case search(text: String)
    /// An empty list or filter: a title, a symbol and a description.
    case empty(title: String, symbol: SymbolRole, description: String)
}

/// The SwiftUI wrapper over `ContentUnavailableView` for the sidebar's empty states (DESIGN.md C21), hosted in AppKit
/// with `FabricUnavailableView.hosting(_:)`.
///
/// ```swift
/// let host = FabricUnavailableView.hosting(.search(text: query))
/// ```
package struct FabricUnavailableView: View {
    /// What the view shows.
    package let content: UnavailableContent

    /// A view showing `content`.
    package init(_ content: UnavailableContent) {
        self.content = content
    }

    /// The system's unavailable view.
    package var body: some View {
        switch content {
        case .search(let text):
            ContentUnavailableView.search(text: text)
        case .empty(let title, let symbol, let description):
            ContentUnavailableView(title, systemImage: FabricSymbol.name(symbol), description: Text(description))
        }
    }

    /// The view in an AppKit hosting view.
    @MainActor
    package static func hosting(_ content: UnavailableContent) -> NSView {
        NSHostingView(rootView: FabricUnavailableView(content))
    }
}

/// What a skeleton stands in for (DESIGN.md C21).
nonisolated package enum SkeletonKind: Sendable, Hashable, CaseIterable {
    /// A conversation row: a grey avatar circle and two bars, 60 and 40 percent wide.
    case row
    /// Bubbles: grey capsules of three widths.
    case bubbles
}

/// A skeleton (DESIGN.md C21): shapes in `skeleton` that never shimmer, shown only when loading takes longer than
/// 150 ms (`SkeletonView.delay`).
///
/// ```swift
/// let skeleton = SkeletonView(kind: .row)
/// ```
package final class SkeletonView: NSView {
    /// What the skeleton stands in for.
    package let kind: SkeletonKind
    /// The display options its fill follows (Increase Contrast takes `tertiarySystemFill`).
    package var options: DisplayOptions = .standard {
        didSet { needsDisplay = true }
    }

    /// How long loading must take before a skeleton appears.
    package static let delay: Duration = .milliseconds(150)
    /// The height of a bar.
    package static let barHeight: CGFloat = 8
    /// A bar's corner radius.
    package static let barRadius: CGFloat = 4
    /// The bars' widths as shares of the text column.
    package static let barShares: [CGFloat] = [0.6, 0.4]
    /// The bubble capsules' widths as shares of the maximum bubble width.
    package static let bubbleShares: [CGFloat] = [0.55, 0.8, 0.35]

    /// A skeleton of `kind`.
    package init(kind: SkeletonKind) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: kind == .row ? FabricMetric[.rowHeight] : 140))
        setAccessibilityElement(false)
    }

    /// Skeletons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The frames of the shapes, in view coordinates (not flipped).
    package var shapeFrames: [CGRect] {
        switch kind {
        case .row:
            let avatar = FabricMetric[.rowAvatar]
            let leading = FabricMetric[.rowAvatarLeading]
            let textX = FabricMetric[.rowTextLeading]
            let column = max(0, bounds.width - textX - FabricMetric[.rowTrailing])
            let circle = CGRect(x: leading, y: (bounds.height - avatar) / 2, width: avatar, height: avatar)
            let bars = Self.barShares.enumerated().map { index, share in
                CGRect(x: textX, y: bounds.midY + (index == 0 ? 4 : -4 - Self.barHeight), width: column * share, height: Self.barHeight)
            }
            return [circle] + bars
        case .bubbles:
            let maximum = FabricMetric.maxBubbleWidth(transcriptWidth: bounds.width)
            let height = FabricMetric[.composerFieldHeight]
            let margin = FabricMetric[.transcriptMargin]
            return Self.bubbleShares.enumerated().map { index, share in
                CGRect(x: margin, y: bounds.maxY - CGFloat(index &+ 1) * (height + FabricMetric[.runGap]), width: maximum * share, height: height)
            }
        }
    }

    /// Draws the shapes.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: options.contrast)
        FabricColor.resolved(.skeleton, in: appearance).color.setFill()
        for (index, frame) in shapeFrames.enumerated() {
            let radius: CGFloat
            switch (kind, index) {
            case (.row, 0): radius = frame.height / 2
            case (.row, _): radius = Self.barRadius
            case (.bubbles, _): radius = frame.height / 2
            }
            NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
        }
    }
}
