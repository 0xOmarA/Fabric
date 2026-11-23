package import AppKit

/// C66's fixed title and scrolling reaction groups, with delayed loading beneath their known counts.
package final class ReactionsPopoverView: NSView {
    /// One already bound row in the scrolling body.
    package struct Row {
        /// A native compact group heading, result or notice.
        package let view: NSView
        /// Marks a new group and its gap from the preceding group.
        package let startsGroup: Bool

        /// The narrow presentation input supplied by the reaction list.
        package init(view: NSView, startsGroup: Bool = false) {
            self.view = view
            self.startsGroup = startsGroup
        }
    }

    /// The popover's reading width.
    package static let width: CGFloat = 300
    /// The viewport grows to this height, after which the people scroll.
    package static let maximumHeight: CGFloat = 420
    /// The title strip above the scrolling content.
    package static let titleHeight: CGFloat = 36
    /// The bottom margin and clear gap between neighbouring groups.
    private static let groupGap: CGFloat = 8
    /// The title's leading and trailing inset.
    private static let titleInset: CGFloat = 14
    /// The title's type size.
    package static let titlePointSize: CGFloat = 13.5
    /// The placeholder's name bar uses the usual compact list's height and first share.
    private static let barHeight: CGFloat = 8
    /// The first compact name placeholder uses 42 per cent of the real name slot.
    private static let barShare: CGFloat = 0.42
    /// The compact portrait's corner radius.
    private static let pictureRadius: CGFloat = 5

    /// The native scroll region is visible beneath the fixed title.
    private let scroll = NSScrollView()
    /// The document uses the same top-down coordinates as its compact rows.
    private let document = ReactionsPopoverDocument()
    /// The title outside the scroll region.
    private let title: NSTextField
    /// The compact geometry of the real portrait and name slots.
    private let variant: CompactListRowVariant
    /// The accessible name of the placeholder group.
    private let loadingLabel: String
    /// The skeleton colour follows the popover's current appearance.
    private let placeholderInk: (NSAppearance) -> NSColor
    /// The current reading timer; a result cancels it immediately.
    private var loading: Task<Void, Never>?
    /// Reports the group's fitted popover size to the native presenter.
    package var sizeChanged: (CGSize) -> Void = { _ in }
    /// The height the title and rows ask for, up to `maximumHeight`, before the presenter's limit.
    package private(set) var naturalHeight: CGFloat
    /// The tallest the presenter has room for where the popover shows (C-415); the people scroll past it.
    package var heightLimit: CGFloat = .greatestFiniteMagnitude {
        didSet {
            if heightLimit != oldValue { fit() }
        }
    }
    /// The shortest list worth showing: the title and two rows.
    package var minimumHeight: CGFloat { Self.titleHeight + 2 * variant.height }


    /// Makes a native list at the reaction popover's compact width.
    package init(
        title words: String, font: NSFont, ink: NSColor, variant: CompactListRowVariant, loadingLabel: String,
        placeholderInk: @escaping (NSAppearance) -> NSColor
    ) {
        self.variant = variant
        self.loadingLabel = loadingLabel
        self.placeholderInk = placeholderInk
        title = NSTextField(labelWithString: words)
        naturalHeight = Self.titleHeight + variant.height
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.titleHeight + variant.height))
        title.font = font
        title.textColor = ink
        title.setAccessibilityRole(.staticText)
        title.cell?.setAccessibilityRole(.staticText)
        addSubview(title)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        setAccessibilityLabel(words)
    }

    /// The popover is composed in code.
    package required init?(coder: NSCoder) { nil }

    /// Fixed title and body flow from the top.
    package override var isFlipped: Bool { true }

    /// Begins with the known headings and adds the loading silhouettes only after the grace period.
    package func beginReading(_ headings: [Row], wait: @escaping @MainActor () async throws -> Void) {
        _ = show(headings)
        loading = ComponentTask.start { [weak self] in
            do {
                try await wait()
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.loading = nil
            _ = self.apply(headings, skeletons: true)
        }
    }

    /// Ends any delayed read, then lays out the supplied people or notice.
    package func show(_ rows: [Row]) -> CGSize {
        loading?.cancel()
        loading = nil
        return apply(rows, skeletons: false)
    }

    /// Places the compact states beneath the same fixed title.
    private func apply(_ rows: [Row], skeletons: Bool) -> CGSize {
        document.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        var announced = false
        for (index, row) in rows.enumerated() {
            if row.startsGroup && index > 0 { y += Self.groupGap }
            y = append(row.view, at: y)
            if skeletons && row.startsGroup {
                let wait = skeleton(at: y)
                wait.setAccessibilityElement(!announced)
                announced = true
                y = append(wait, at: y)
            }
        }
        document.setFrameSize(CGSize(width: Self.width, height: y + Self.groupGap))
        naturalHeight = min(Self.titleHeight + document.frame.height, Self.maximumHeight)
        return fit()
    }

    /// Takes the natural height within the presenter's limit and tells the presenter.
    @discardableResult
    private func fit() -> CGSize {
        let fitted = CGSize(width: Self.width, height: min(naturalHeight, heightLimit))
        setFrameSize(fitted)
        place()
        sizeChanged(fitted)
        return fitted
    }

    /// Places one measured compact row into the document.
    private func append(_ view: NSView, at y: CGFloat) -> CGFloat {
        view.frame = CGRect(x: 0, y: y, width: Self.width, height: variant.height)
        document.addSubview(view)
        return view.frame.maxY
    }

    /// Reuses the compact entry's portrait and name slots for the temporary shapes.
    private func skeleton(at y: CGFloat) -> SkeletonPlaceholderView {
        let bounds = CGRect(x: 0, y: 0, width: Self.width, height: variant.height)
        let parts = variant.frames(in: bounds, role: .entry, hasLeading: true, titleWidth: bounds.width, detailWidth: 0, rtl: userInterfaceLayoutDirection == .rightToLeft)
        let bar = CGRect(
            x: parts.title.minX, y: (bounds.height - Self.barHeight) / 2, width: (parts.title.width * Self.barShare).rounded(), height: Self.barHeight)
        let shapes = [
            SkeletonPlaceholderShape(frame: parts.leading, radius: Self.pictureRadius),
            SkeletonPlaceholderShape(frame: bar, radius: Self.barHeight / 2),
        ]
        return SkeletonPlaceholderView(
            shapes: shapes, fade: .none, label: loadingLabel, frame: bounds.offsetBy(dx: 0, dy: y), ink: placeholderInk)
    }

    /// The title and body follow any native popover resize.
    package override func layout() {
        super.layout()
        place()
    }

    /// The fixed title and scrolling viewport use the same top-down height reservation.
    private func place() {
        let height = min(title.fittingSize.height.rounded(.up), Self.titleHeight)
        title.frame = CGRect(
            x: Self.titleInset, y: ((Self.titleHeight - height) / 2).rounded(.down),
            width: max(bounds.width - 2 * Self.titleInset, 0), height: height)
        scroll.frame = CGRect(x: 0, y: Self.titleHeight, width: bounds.width, height: max(bounds.height - Self.titleHeight, 0))
    }
}

/// The mounted compact rows of a reaction popover, measured from the top.
private final class ReactionsPopoverDocument: NSView {
    /// The rows' y positions increase towards the bottom.
    override var isFlipped: Bool { true }
}
