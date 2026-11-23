package import AppKit

/// The compact conversation placeholders used before startup and while the first sync fills the list.
package final class SidebarLoadingRows: NSView {
    /// The eight compact rows in the loading state.
    private static let count = 8
    /// The fraction of the row's name column to reserve for each bar.
    private static let barFractions: [CGFloat] = [0.60, 0.45, 0.70, 0.55]
    /// The block follows the small avatar's corners.
    private static let blockRadius: CGFloat = 5
    /// The reference single-line ink placeholder.
    private static let barHeight: CGFloat = 8
    /// The startup chrome remains while the body loads.
    private let title: NSTextField?
    /// Startup before a session footer exists supplies its existing status here.
    private let status: NSTextField?
    /// The exact compact height, block position and size for this list.
    private let pitch: CGFloat
    /// Distance from the leading edge to the avatar.
    private let glyphX: CGFloat
    /// The avatar's side.
    private let blockSide: CGFloat
    /// Distance from the leading edge to the name column.
    private let nameX: CGFloat
    /// The design role on the current sidebar surface.
    private let ink: (NSAppearance) -> NSColor
    /// The accessibility label to announce when these rows stand in for loading content.
    private let label: String
    /// The shared loading surface owns all of the shapes.
    private var surface: SkeletonPlaceholderView?
    /// Keeps current measurements throughout a live window resize.
    private var previousFrame: CGRect?

    /// Whether the delay elapsed while the visible scope is waiting for its first rows.
    package var showsRows = false {
        didSet {
            guard showsRows != oldValue else { return }
            needsLayout = true
        }
    }

    /// An inline loading body or the same body between startup title and status.
    package init(pitch: CGFloat, glyphX: CGFloat, blockSide: CGFloat, nameX: CGFloat, label: String,
                 title: NSAttributedString? = nil, status: NSAttributedString? = nil, ink: @escaping (NSAppearance) -> NSColor) {
        self.pitch = pitch
        self.glyphX = glyphX
        self.blockSide = blockSide
        self.nameX = nameX
        self.label = label
        self.ink = ink
        self.title = title.map(NSTextField.init(labelWithAttributedString:))
        self.status = status.map(NSTextField.init(labelWithAttributedString:))
        super.init(frame: .zero)
        clipsToBounds = true
        if let title = self.title { addSubview(title) }
        if let status = self.status { addSubview(status) }
    }

    /// The surrounding window supplies the role and startup copy.
    package required init?(coder: NSCoder) { nil }

    /// Only real rows receive mouse input.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Uses the same top-to-bottom coordinates as the shared shape renderer.
    package override var isFlipped: Bool { true }

    /// Preserves the header and reserves a footer line while the first rows load.
    package override func layout() {
        super.layout()
        let headingHeight: CGFloat = title == nil ? 0 : 70
        let footHeight: CGFloat = status == nil ? 0 : 38
        let labelInset: CGFloat = 16
        let labelHeight: CGFloat = 22
        let labelWidth = max(bounds.width - 2 * labelInset, 0)
        title?.frame = CGRect(x: labelInset, y: 17, width: labelWidth, height: 28)
        status?.frame = CGRect(x: labelInset, y: max(bounds.height - 30, headingHeight), width: labelWidth, height: labelHeight)
        status?.isHidden = !showsRows
        let frame = CGRect(x: 0, y: headingHeight, width: bounds.width, height: max(bounds.height - headingHeight - footHeight, 0))
        guard showsRows, frame.width > 0, frame.height > 0 else {
            surface?.removeFromSuperview()
            surface = nil
            previousFrame = nil
            return
        }
        guard frame != previousFrame else { return }
        previousFrame = frame
        surface?.removeFromSuperview()
        let shapes = Self.shapes(pitch: pitch, glyphX: glyphX, blockSide: blockSide, nameX: nameX, width: frame.width)
        let placeholder = SkeletonPlaceholderView(shapes: shapes, fade: .none, label: label, frame: frame, ink: ink)
        placeholder.clipsToBounds = true
        surface = placeholder
        addSubview(placeholder, positioned: .below, relativeTo: nil)
    }

    /// One avatar-shaped block and one bar per row, in the same columns as the loaded list.
    package static func shapes(pitch: CGFloat, glyphX: CGFloat, blockSide: CGFloat, nameX: CGFloat, width: CGFloat) -> [SkeletonPlaceholderShape] {
        let textWidth = max(width - nameX - glyphX, 0)
        return (0..<count).flatMap { index -> [SkeletonPlaceholderShape] in
            let midY = (CGFloat(index) + 0.5) * pitch
            let block = CGRect(x: glyphX, y: midY - blockSide / 2, width: blockSide, height: blockSide)
            let bar = CGRect(x: nameX, y: midY - barHeight / 2, width: textWidth * barFractions[index % barFractions.count], height: barHeight)
            return [.init(frame: block, radius: blockRadius), .init(frame: bar, radius: barHeight / 2)]
        }
    }
}
