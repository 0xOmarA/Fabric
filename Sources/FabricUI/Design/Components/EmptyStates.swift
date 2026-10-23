package import AppKit
internal import FabricStrings
package import SwiftUI

/// The transcript pane's text-only empty state (DESIGN.md C21, [M 44]): centred, a title in `emptyTitle` (26 bold,
/// secondary), one or two lines of `emptyBody` whose capitals start `emptyTitleToBody` (23 pt) below the title's
/// baseline, then at most two small push buttons, a destructive one with red text. Used for No Conversation Selected
/// and every other transcript-pane empty state.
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
    /// The space between the buttons, and half the space between the text and the buttons.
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
        let bodyGap = bodyField.map(titleToBodyFrameGap(body:)) ?? 0
        let total = titleSize.height + (bodyField == nil ? 0 : bodyGap + bodySize.height) + (buttonViews.isEmpty ? 0 : Self.gap * 2 + buttonsHeight)
        var top = (bounds.height + total) / 2
        titleField.frame = CGRect(x: (bounds.width - titleSize.width) / 2, y: top - titleSize.height, width: titleSize.width, height: titleSize.height)
        top -= titleSize.height
        if let bodyField {
            top -= bodyGap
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

    /// The space between the title's frame and the body's frame that puts the body's capitals `emptyTitleToBody` below
    /// the title's baseline [M 44]: the gap is measured on the ink, so it holds whatever padding the fields draw with.
    private func titleToBodyFrameGap(body: NSTextField) -> CGFloat {
        let titleBelowBaseline = titleField.fittingSize.height - titleField.firstBaselineOffsetFromTop
        let capitalsInset = body.firstBaselineOffsetFromTop - (body.font?.capHeight ?? 0)
        return max(0, FabricMetric[.emptyTitleToBody] - titleBelowBaseline - capitalsInset)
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
    /// A search with no results: "No Results" over "Check the spelling or try a new search." with `magnifyingglass`,
    /// the words of Messages' state [M 40], without the query.
    case search
    /// An empty list or filter: a title, a symbol and a description.
    case empty(title: String, symbol: SymbolRole, description: String)

    /// The title.
    var title: String {
        switch self {
        case .search: L10n.designSearchNoResultsTitle()
        case .empty(let title, _, _): title
        }
    }

    /// The text under the title.
    var description: String {
        switch self {
        case .search: L10n.designSearchNoResultsBody()
        case .empty(_, _, let description): description
        }
    }

    /// The symbol over the title.
    var symbol: SymbolRole {
        switch self {
        case .search: .search
        case .empty(_, let symbol, _): symbol
        }
    }
}

/// The sidebar's empty states (DESIGN.md C21): a SwiftUI view hosted in AppKit with `FabricUnavailableView.hosting(_:)`,
/// laid out as `ContentUnavailableView` lays its parts out (centred, the symbol over the title over the text) and drawn
/// as Messages draws its search state [M 40]: the symbol 51 pt of ink high (`unavailableSymbol`) in
/// `tertiaryLabelColor`, the title in `unavailableTitle` (17 bold, `labelColor`) 18.5 pt of ink below it, and the text in
/// `unavailableBody` (11 regular, `secondaryLabelColor`) 12 pt of ink under the title. The system view itself draws its
/// title secondary, its text at 15 to 17 pt and its symbol at 35 pt, and sets the fonts of everything in its label and
/// description over the ones given (checked by rendering), so it cannot take Messages' look.
///
/// ```swift
/// let host = FabricUnavailableView.hosting(.search)
/// ```
package struct FabricUnavailableView: View {
    /// What the view shows.
    package let content: UnavailableContent

    /// The ink gap between the symbol's lowest point and the title's capitals [M 40].
    package static let symbolToTitleInk: CGFloat = 18.5
    /// The ink gap between the title's baseline and the text's capitals [M 40].
    package static let titleToBodyInk: CGFloat = 12

    /// A view showing `content`.
    package init(_ content: UnavailableContent) {
        self.content = content
    }

    /// The symbol, the title and the text, centred in the space the view is given.
    package var body: some View {
        let title = FabricFont.font(.unavailableTitle)
        let text = FabricFont.font(.unavailableBody)
        VStack(spacing: 0) {
            Image(nsImage: Self.inkImage(content.symbol))
                .renderingMode(.template)
                .foregroundStyle(Color(nsColor: FabricColor.color(.tertiaryLabel)))
                .accessibilityHidden(true)
            Text(content.title)
                .font(Font(title))
                .foregroundStyle(Color(nsColor: FabricColor.color(.label)))
                .padding(.top, max(0, Self.symbolToTitleInk - Self.capitalsInset(of: title)))
            Text(content.description)
                .font(Font(text))
                .foregroundStyle(Color(nsColor: FabricColor.color(.secondaryLabel)))
                .multilineTextAlignment(.center)
                .padding(.top, max(0, Self.titleToBodyInk + title.descender - Self.capitalsInset(of: text)))
        }
        .padding(.horizontal, Self.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// The room kept on either side of the text, as `ContentUnavailableView` keeps it.
    private static let horizontalPadding: CGFloat = 16

    /// `symbol` as a template image exactly as large as its ink, `unavailableSymbol` high: a symbol image is larger
    /// than its ink by padding that differs from symbol to symbol, so the ink gap to the title is set on the ink itself.
    /// The symbol is a vector, so the image draws sharp at any backing scale.
    private static func inkImage(_ symbol: SymbolRole) -> NSImage {
        guard let image = FabricSymbol.image(symbol, pointSize: measuredPointSize), let ink = SymbolInk.bounds(of: image), ink.height > 0 else {
            return NSImage()
        }
        let scale = FabricMetric[.unavailableSymbol] / ink.height
        let cropped = NSImage(size: CGSize(width: ink.width * scale, height: ink.height * scale), flipped: false) { _ in
            image.draw(in: CGRect(x: -ink.minX * scale, y: -ink.minY * scale, width: image.size.width * scale, height: image.size.height * scale))
            return true
        }
        cropped.isTemplate = true
        return cropped
    }

    /// The point size a symbol's ink is measured at.
    private static let measuredPointSize: CGFloat = 100

    /// How far below the top of a line of `font` its capitals start.
    private static func capitalsInset(of font: NSFont) -> CGFloat {
        font.ascender - font.capHeight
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
