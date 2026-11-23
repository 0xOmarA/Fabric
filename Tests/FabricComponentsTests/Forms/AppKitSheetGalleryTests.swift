import AppKit
import FabricComponents
import Testing

/// Geometry of the AppKit form shell at each shipped width and appearance.
@MainActor
struct AppKitSheetGalleryTests {
    /// The pending message has one shared busy sign next to the sentence before the footer.
    @Test func pendingSheetProgressStaysBesideItsSentence() {
        // Arrange
        let sign = NSView()
        sign.translatesAutoresizingMaskIntoConstraints = false
        sign.widthAnchor.constraint(equalToConstant: 14).isActive = true
        sign.heightAnchor.constraint(equalToConstant: 14).isActive = true
        let sentence = NSTextField(labelWithString: "Saving changes…")

        // Act
        let row = AppKitFormLayout.submissionProgress(indicator: sign, sentence: sentence)
        row.setFrameSize(row.fittingSize)
        row.layoutSubtreeIfNeeded()
        let signLayout = sign.alignmentRect(forFrame: sign.frame)
        let sentenceLayout = sentence.alignmentRect(forFrame: sentence.frame)

        // Assert
        #expect(row.arrangedSubviews.first === sign && row.arrangedSubviews.last === sentence)
        #expect(sentenceLayout.minX - signLayout.maxX == 8)
        #expect(signLayout.midY == sentenceLayout.midY)
    }

    /// The native editable rectangle reserves the whole line contract and the same inset at either edge.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func multilineFieldsReserveEveryLineBeforeFirstFocus(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let box = NSView()
        box.appearance = native
        let field = NSView()
        field.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(field)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 372),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
        ])

        // Act
        AppKitFormLayout.installMultilineHeight(in: box, field: field, lines: 3)
        box.setFrameSize(box.fittingSize)
        box.layoutSubtreeIfNeeded()
        let editable = field.frame

        // Assert
        #expect(box.bounds.size == CGSize(width: 372, height: 92))
        #expect(editable == CGRect(x: 12, y: 10, width: 348, height: 72))
    }

    /// The close target follows the title and the footer follows the final body or refusal at either height.
    @Test(arguments: [420.0, 440.0, 480.0, 520.0], ComponentGalleryAppearance.allCases)
    func nativeSheetsKeepTheirInsetsAndActionOrder(available: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width = CGFloat(available)
        let native = try #require(NSAppearance(named: appearance.appearance))
        let plain = Sample(width: width, appearance: native)
        let detail = Sample(width: width, appearance: native, refusalHeight: 18)
        let wrapped = Sample(width: width, appearance: native, refusalHeight: 58)

        // Act
        let short = plain.layout()
        let tall = detail.layout()
        let longer = wrapped.layout()

        // Assert
        #expect(short == CGSize(width: width, height: 188))
        #expect(tall == CGSize(width: width, height: 288))
        #expect(longer == CGSize(width: width, height: 328))
        for sample in [plain, detail, wrapped] {
            let title = sample.frame(of: sample.title)
            let close = sample.frame(of: sample.close)
            let body = sample.frame(of: sample.field)
            let cancel = sample.frame(of: sample.cancel)
            let confirm = sample.frame(of: sample.confirm)
            #expect(title.origin == CGPoint(x: 24, y: 24))
            #expect(close == CGRect(x: width - 46, y: 22, width: 28, height: 28))
            #expect(body.minX == 24 && body.width == width - 48)
            #expect(confirm.maxX == width - 24 && confirm.minX - cancel.maxX == 10)
            #expect(sample.surface.bounds.height - confirm.maxY == 24)
        }
        let foot = detail.frame(of: detail.confirm)
        let refusal = try #require(detail.notice)
        let step = try #require(detail.step)
        #expect(detail.frame(of: step).minX == 24)
        #expect(detail.frame(of: step).midY == foot.midY)
        #expect(foot.minY - detail.frame(of: refusal).maxY == 24)
    }

    /// The reusable shell receives just the caller's views and spacing.
    @MainActor
    private struct Sample {
        /// The AppKit host publishes fitted size through its ordinary controller API.
        let controller = NSViewController()
        /// The surface being laid out.
        let surface = NSView()
        /// The heading.
        let title = Tile(width: 118, height: 24)
        /// The close hit target.
        let close = Tile(width: 28, height: 28)
        /// The body field.
        let field = Tile(height: 32)
        /// Cancel, first in the footer action group.
        let cancel = Tile(width: 80, height: 36)
        /// Confirm, at the footer's trailing edge.
        let confirm = Tile(width: 80, height: 36)
        /// The validation message and its current height.
        let notice: Tile?
        /// The leading step label.
        let step: Tile?

        /// Installs the plain or stepped form.
        init(width: CGFloat, appearance: NSAppearance, refusalHeight: CGFloat? = nil) {
            let expanded = refusalHeight != nil
            surface.appearance = appearance
            surface.translatesAutoresizingMaskIntoConstraints = false
            controller.view = surface
            notice = refusalHeight.map { Tile(width: 145, height: $0) }
            step = expanded ? Tile(width: 56, height: 18) : nil
            let extras = expanded ? [Tile(height: 24)] : []
            let body = AppKitFormLayout.column([field] + extras, spacing: 16)
            AppKitFormLayout.installSheet(
                in: surface, width: width, inset: 24, title: title, subtitle: expanded ? Tile(width: 135, height: 14) : nil,
                close: close, body: body, titleGap: expanded ? 30 : 24, notice: notice, leading: step, actions: [cancel, confirm]
            )
        }

        /// Fits the detached form from its constraints, then applies the size a sheet window would take.
        func layout() -> CGSize {
            surface.layoutSubtreeIfNeeded()
            AppKitFormLayout.publishSize(of: surface, to: controller)
            let size = controller.preferredContentSize
            surface.setFrameSize(size)
            surface.layoutSubtreeIfNeeded()
            return size
        }

        /// A slot's rectangle in top-leading sheet coordinates.
        func frame(of view: NSView) -> CGRect {
            let frame = view.convert(view.bounds, to: surface)
            return CGRect(x: frame.minX, y: surface.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    /// A view with fixed text or control dimensions. Body fields take the full column width.
    private final class Tile: NSView {
        /// The intrinsic width when the surrounding layout does not supply it.
        private let width: CGFloat
        /// The natural height of the supplied text or control.
        private let height: CGFloat

        /// The requested natural width and height.
        override var intrinsicContentSize: NSSize { NSSize(width: width, height: height) }

        /// Creates a view to receive the same constraints as real sheet content.
        init(width: CGFloat = NSView.noIntrinsicMetric, height: CGFloat) {
            self.width = width
            self.height = height
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            setContentHuggingPriority(.required, for: .vertical)
            setContentCompressionResistancePriority(.required, for: .vertical)
            if width != NSView.noIntrinsicMetric {
                setContentHuggingPriority(.required, for: .horizontal)
                setContentCompressionResistancePriority(.required, for: .horizontal)
            }
        }

        /// The probes are created in code.
        required init?(coder: NSCoder) { nil }
    }
}
