package import AppKit
package import SwiftUI

/// C67's measured sizes for a verification subject.
nonisolated package enum VerificationContentMetrics {
    /// The square occupied by the shared portrait or device tile.
    package static let pictureSide: CGFloat = 36
    /// The symbol centred on the device tile.
    package static let deviceGlyphSide: CGFloat = 17
    /// Side of a code tile or height of the numerical field.
    static let tile: CGFloat = 64
    /// Space between code tiles.
    static let tileGap: CGFloat = 10
    /// Space between the tile and its caption.
    static let captionGap: CGFloat = 6
    /// Space between the method picker and its code.
    static let methodGap: CGFloat = 16
    /// The largest number of methods shown in the picker.
    static let methodWidth: CGFloat = 172
    /// The common corner radius of tiles and previews.
    static let radius: CGFloat = 12
    /// The code plate's hairline stroke.
    static let edge: CGFloat = 1
    /// The font size of each comparison emoji.
    static let emoji: CGFloat = 40

    /// Applies the device glyph's ink inside its decorative tile.
    package static func deviceGlyph(_ image: NSImage?, ink: Color) -> some View {
        Image(nsImage: image ?? NSImage())
            .renderingMode(.template)
            .foregroundStyle(ink)
            .accessibilityHidden(true)
    }
}

/// C67's subject row: the same arrangement for an account portrait and an own-device glyph.
package struct VerificationSubjectRow<Picture: View, Name: View, Identifier: View>: View {
    /// The picture of this account or device.
    private let picture: Picture
    /// The display name.
    private let name: Name
    /// The Matrix ID or device ID, absent while a broadcast request has no responding device.
    private let identifier: Identifier

    /// Arranges the supplied display facts; the caller resolves fonts and picture demand for its account.
    package init(@ViewBuilder picture: () -> Picture, @ViewBuilder name: () -> Name, @ViewBuilder identifier: () -> Identifier) {
        self.picture = picture()
        self.name = name()
        self.identifier = identifier()
    }

    /// The picture and identity in reading order.
    package var body: some View {
        HStack(spacing: 12) {
            picture.frame(width: VerificationContentMetrics.pictureSide, height: VerificationContentMetrics.pictureSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                name
                identifier
            }
        }
    }
}

/// The 36 pt neutral C67 tile when verification is of another own device.
package struct VerificationDeviceTile<Icon: View>: View {
    /// The appearance's glyph tile fill.
    private let fill: Color
    /// The device-specific symbol.
    private let icon: Icon

    /// Fits a caller-supplied device symbol to the tile.
    package init(fill: Color, @ViewBuilder icon: () -> Icon) {
        self.fill = fill
        self.icon = icon()
    }

    /// The neutral tile with its decorative glyph.
    package var body: some View {
        icon.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Fits the verification subject, instructions and active step into the shared sheet shell.
package struct VerificationContent<Subject: View, Instruction: View, Phase: View>: View {
    /// The optional picture, name and ID.
    private let subject: Subject
    /// The step instructions and any notices.
    private let instruction: Instruction
    /// The comparison, camera or other active step.
    private let phase: Phase

    /// Places the subject above the instruction and step in their reading order.
    package init(@ViewBuilder subject: () -> Subject, @ViewBuilder instruction: () -> Instruction, @ViewBuilder phase: () -> Phase) {
        self.subject = subject()
        self.instruction = instruction()
        self.phase = phase()
    }

    /// Uses the same distances for either kind of verification target.
    package var body: some View {
        VStack(alignment: .leading, spacing: SheetShellMetrics.verificationSubjectGap) {
            subject
            VStack(alignment: .leading, spacing: SheetShellMetrics.verificationContentGap) {
                instruction
                phase
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The methods available to the person comparing an agreed code.
nonisolated package enum VerificationDisplayMethod: Hashable, Sendable {
    /// Seven emoji and their names.
    case emoji
    /// Three groups of digits.
    case numbers
}

/// One visible emoji and its spoken caption.
nonisolated package struct VerificationCodeSymbol: Sendable {
    /// The emoji.
    let emoji: String
    /// The localized name of the emoji.
    let name: String

    /// Pairs a symbol with its accessible caption.
    package init(_ emoji: String, name: String) {
        self.emoji = emoji
        self.name = name
    }
}

/// Shows either available comparison method without changing the verification protocol.
package struct VerificationComparisonCard: View {
    /// The agreed emoji in order.
    private let symbols: [VerificationCodeSymbol]
    /// The agreed numeric code in display order.
    private let numbers: [Int]
    /// The caller also uses the selection to word the step instructions.
    @Binding private var method: VerificationDisplayMethod
    /// Colors and typography supplied by the app's design roles.
    private let fill: Color
    /// The plate's border.
    private let edge: Color
    /// The caption ink.
    private let meta: Color
    /// The caption typography.
    private let caption: Font
    private let columnWidth: CGFloat
    /// The typography of the numeric comparison.
    private let digits: Font

    /// Displays only agreed methods and makes both accessible when both are present.
    package init(
        symbols: [VerificationCodeSymbol], numbers: [Int], method: Binding<VerificationDisplayMethod>,
        fill: Color, edge: Color, meta: Color, caption: Font, columnWidth: CGFloat, digits: Font
    ) {
        self.symbols = symbols
        self.numbers = numbers
        self._method = method
        self.fill = fill
        self.edge = edge
        self.meta = meta
        self.caption = caption
        self.columnWidth = columnWidth
        self.digits = digits
    }

    /// Makes the comparison mode local to the display and keeps the outer footer stable.
    package var body: some View {
        VStack(spacing: VerificationContentMetrics.methodGap) {
            if !symbols.isEmpty && !numbers.isEmpty {
                Picker("Comparison method", selection: $method) {
                    Text("Emoji").tag(VerificationDisplayMethod.emoji)
                    Text("Numbers").tag(VerificationDisplayMethod.numbers)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: VerificationContentMetrics.methodWidth)
            }
            if symbols.isEmpty || (method == .numbers && !numbers.isEmpty) {
                Text(numbers.map(Self.codeGroup).joined(separator: " – "))
                    .font(digits.monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .frame(height: VerificationContentMetrics.tile)
                    .background(plate)
            } else {
                VerificationSymbolLayout(minimum: columnWidth, gap: VerificationContentMetrics.tileGap) {
                    ForEach(symbols.indices, id: \.self) { index in
                        let symbol = symbols[index]
                        VStack(spacing: VerificationContentMetrics.captionGap) {
                            Text(symbol.emoji)
                                .font(.system(size: VerificationContentMetrics.emoji))
                                .frame(width: VerificationContentMetrics.tile, height: VerificationContentMetrics.tile)
                                .background(plate)
                                .accessibilityHidden(true)
                            Text(symbol.name)
                                .font(caption)
                                .foregroundStyle(meta)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Uses the same four ASCII digits in every locale.
    private nonisolated static func codeGroup(_ number: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    /// The same edge and fill wrap emoji tiles and the numbers line.
    private var plate: some View {
        RoundedRectangle(cornerRadius: VerificationContentMetrics.radius)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: VerificationContentMetrics.radius).strokeBorder(edge, lineWidth: VerificationContentMetrics.edge))
    }
}

/// Measures all seven SAS symbols, including rows below the fold, so assistive readers retain the full sequence.
private struct VerificationSymbolLayout: Layout {
    let minimum: CGFloat
    let gap: CGFloat

    private func geometry(_ available: CGFloat?, _ cells: Subviews) -> (columns: Int, width: CGFloat, cell: CGSize) {
        let ideal = max(0, (minimum + gap) * CGFloat(cells.count) - gap)
        let width = available.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
        let columns = max(1, Int(min(CGFloat(cells.count), (width + gap) / (minimum + gap))))
        let cellWidth = max(0, (width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        let height = cells.map { $0.sizeThatFits(.init(width: cellWidth, height: nil)).height }.max() ?? 0
        return (columns, width, CGSize(width: cellWidth, height: height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let g = geometry(proposal.width, subviews)
        let rows = (subviews.count + g.columns - 1) / g.columns
        return CGSize(width: g.width, height: CGFloat(rows) * g.cell.height + CGFloat(max(0, rows - 1)) * gap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let g = geometry(bounds.width, subviews)
        for (i, view) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(i % g.columns) * (g.cell.width + gap) + g.cell.width / 2
            let y = bounds.minY + CGFloat(i / g.columns) * (g.cell.height + gap)
            view.place(at: CGPoint(x: x, y: y), anchor: .top, proposal: .init(width: g.cell.width, height: nil))
        }
    }
}
