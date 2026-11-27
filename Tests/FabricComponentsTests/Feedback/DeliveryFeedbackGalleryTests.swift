import AppKit
import FabricComponents
import Testing

/// Failed and quiet delivery rows share their geometry at conversation and thread widths.
@MainActor
struct DeliveryFeedbackGalleryTests {
    /// A passive or actionable footer in a measured text column.
    enum Example: CaseIterable, Sendable {
        /// A held action that needs no decision.
        case quiet
        /// A refused send whose reason has no remedy.
        case refusal
        /// A failed send in the ordinary conversation.
        case conversation
        /// A reason punctuated with a colon in a 320 pt Thread.
        case olderVersion
        /// A short thread column where the full status and actions need separate lines.
        case narrow
        /// A refused reply in a 320 pt thread: the whole reason over the column, Delete under it (C-113).
        case threadRefusal

        /// The status supplied by the sending model.
        var text: String {
            switch self {
            case .quiet: "Waiting behind a message that was not sent"
            case .refusal, .threadRefusal: "Not delivered · You are not allowed to do that here."
            case .conversation: "Not delivered · The server didn’t answer."
            case .olderVersion: "Reaction not sent: it was written in an older version of Fabric."
            case .narrow: "Your message couldn’t be updated: the server did not answer."
            }
        }

        /// The column after the avatar and outside margins.
        var width: CGFloat { self == .olderVersion || self == .narrow || self == .threadRefusal ? 236 : 440 }

        /// The action title, if the row can perform it.
        var remedy: String? {
            switch self {
            case .quiet, .refusal, .threadRefusal: nil
            case .olderVersion: "Send Now"
            case .conversation, .narrow: "Try Again"
            }
        }
    }

    /// Long copy never consumes the space for the two available actions.
    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func theFooterKeepsBothAvailableActions(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let delete = example == .quiet ? nil : "Delete"
        let layout = DeliveryFeedbackLayout(text: example.text, font: font, dividerFont: font, width: example.width,
                                            remedy: example.remedy, delete: delete)
        let height = layout.height + 9
        let size = CGSize(width: example.width, height: height)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { current in
            let host = FlippedContainerView()
            NSAppearance(named: current.appearance)?.performAsCurrentDrawingAppearance {
                host.wantsLayer = true
                host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            }
            let ink = TranscriptInkView<Line, TranscriptRowInkGalleryTests.Mark>(frame: CGRect(origin: .zero, size: size))
            let colour: NSColor = example == .quiet ? .secondaryLabelColor : .systemRed
            var lines = layout.lines.map { Line(text: $0.text, frame: $0.frame.offsetBy(dx: 0, dy: 4), font: font, ink: colour) }
            if let dot = layout.dot {
                lines.append(Line(text: DeliveryFeedbackLayout.divider, frame: dot.offsetBy(dx: 0, dy: 4), font: font, ink: .secondaryLabelColor))
            }
            ink.show(lines)
            host.addSubview(ink)
            for (title, frame) in [(example.remedy, layout.remedy), (delete, layout.delete)] {
                if let title, let frame {
                    let button = ActionButtonView(frame: frame.offsetBy(dx: 0, dy: 4))
                    button.isBordered = false
                    LinkButtonPresentation.setTitle(title, on: button, font: font, ink: .linkColor)
                    host.addSubview(button)
                }
            }
            return host
        })
        try FrameGalleryPicture.write(bitmap, named: "delivery-\(example)-\(appearance)")

        // Assert
        #expect(bitmap.pixelsHigh == Int(height * 2) && bitmap.pixelsWide == Int(example.width * 2))
        #expect(layout.lines.allSatisfy { $0.frame.maxX <= example.width })
        #expect(layout.lines.map(\.text).joined(separator: " ") == example.text)
        #expect(layout.lines.allSatisfy { $0.frame.width >= ceil(($0.text as NSString).size(withAttributes: [.font: font]).width) })
        #expect([layout.remedy, layout.delete].compactMap { $0 }.allSatisfy { $0.maxX <= example.width })
        if example == .threadRefusal {
            let discard = try #require(layout.delete)
            let lowest = try #require(layout.lines.last).frame
            #expect(layout.lines.count == 2 && discard.minX == 0 && discard.minY > lowest.minY && layout.height == 48, "\(layout.lines) \(discard)")
        } else if example == .refusal {
            #expect(layout.remedy == nil && layout.delete != nil && layout.dot == nil && layout.height == 16)
            #expect(layout.words.width >= (example.text as NSString).size(withAttributes: [.font: font]).width)
        } else if example.remedy == nil {
            #expect(layout.remedy == nil && layout.delete == nil && layout.dot == nil && layout.height == 16)
        } else {
            let remedy = try #require(layout.remedy)
            let discard = try #require(layout.delete)
            #expect(remedy.maxX < discard.minX && discard.minY == remedy.minY)
            if example == .narrow {
                #expect(remedy.minX == 0 && remedy.minY > (layout.lines.last?.frame.minY ?? 0) && layout.height == CGFloat(layout.lines.count + 1) * 16)
            }
            if example == .conversation {
                #expect(remedy.minX == layout.words.maxX + 8 && layout.height == 16)
            }
        }
    }

    /// Supplies the footer's resolved text and ink to the transcript canvas.
    private nonisolated struct Line: TranscriptInkLine {
        /// The original status or divider.
        let text: String
        /// The visible frame in reading order.
        let frame: CGRect
        /// The typeface used to fit the line.
        let font: NSFont
        /// The current appearance's text or divider color.
        let ink: NSColor
        /// The writing direction places the text at the leading edge.
        var alignment: RowLineAlignment { .leading }
        /// The footer uses the font's natural baseline.
        var baseline: CGFloat? { nil }
        /// A delivery status is visible at rest too.
        var showsOnReveal: Bool { false }

        /// Keeps the same words and ink when reflecting the frame.
        func placed(at frame: CGRect) -> Line {
            Line(text: text, frame: frame, font: font, ink: ink)
        }
    }
}
