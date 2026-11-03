import AppKit
import FabricUI
import Foundation
import SwiftUI
import Testing

/// What a columns form draws (DESIGN.md C18, [M 45a]): `FormExplanation` and `FormSectionBreak` of
/// `Sources/FabricUI/Forms/FormHosting.swift`, which every Settings pane, the sign-in and the quit sheet use, drawn in a
/// window as a render draws it.
@MainActor
@Suite
struct FormColumnsDrawingTests {
    /// A columns form's explanation draws in the secondary label colour, not the row labels' colour ("secondary text
    /// under the control"), in light and dark.
    @Test(arguments: [DesignAppearance.light, .dark])
    func columnsExplanationDrawsInTheSecondaryLabelColour(in appearance: DesignAppearance) throws {
        // Arrange
        let probe = LabelProbe(appearance: appearance, size: CGSize(width: 200, height: 60))
        let host = NSHostingView(rootView: FormExplanation("\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}").font(.system(size: 26)))
        host.frame = CGRect(origin: CGPoint(x: 10, y: 10), size: host.fittingSize)
        probe.sheet.addSubview(host)

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: probe.laidOut()))
        let pixel = grid[x: Int(host.frame.midX) * 2, y: Int(host.frame.midY) * 2]
        probe.close()

        // Assert
        let drawn = SRGBValue(red: pixel.red, green: pixel.green, blue: pixel.blue)
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        let secondary = FabricColor.components(of: SystemColour.secondaryLabel.color, in: appearance).over(card)
        let primary = FabricColor.components(of: SystemColour.label.color, in: appearance).over(card)
        #expect(drawn.deltaE(to: secondary) < 3, "drew #\(String(drawn.hex, radix: 16)), expected #\(String(secondary.hex, radix: 16))")
        #expect(drawn.deltaE(to: primary) > 10)
    }

    /// A columns form's section break is a separator across the pane, `FormSectionBreak.inset` (20 pt) in from each
    /// side, not a divider in the control column: a `formWidth` (600 pt) Settings pane draws one row of ink from 20 to
    /// 580 pt.
    @Test func columnsSectionBreakRunsAcrossThePaneInsideItsInset() throws {
        // Arrange
        let width = FabricMetric[.formWidth]
        let form = Form {
            Toggle("Show message previews:", isOn: .constant(true))
            FormSectionBreak()
            LabeledContent("Server:", value: "example.org")
        }
        let host = NSHostingView(rootView: form.fabricForm(.settingsColumns).frame(width: width))
        let probe = LabelProbe(appearance: .dark, size: CGSize(width: width, height: max(80, host.fittingSize.height)))
        host.frame = probe.sheet.bounds
        probe.sheet.addSubview(host)

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: probe.laidOut()))
        probe.close()
        let background = grid[x: 1, y: 1]
        let runs = (0..<grid.height).map { y in SeparatorRun.longest(in: grid, y: y, background: background) }
        let line = runs.max { $0.count < $1.count }

        // Assert
        let found = try #require(line)
        #expect(abs(CGFloat(found.lowerBound) / 2 - FormSectionBreak.inset) <= 1, "\(found)")
        #expect(abs(CGFloat(found.upperBound + 1) / 2 - (width - FormSectionBreak.inset)) <= 1, "\(found)")
    }
}

/// The longest horizontal run of pixels that differ from the background in one row.
enum SeparatorRun {
    /// The longest run in row `y` of pixels more than ΔE 2 from `background`.
    static func longest(in grid: PixelGrid, y: Int, background: SRGBValue) -> ClosedRange<Int> {
        var best = 0...0, start: Int?
        for x in 0...grid.width {
            let differs = x < grid.width && grid[x: x, y: y].deltaE(to: background) > 2
            switch (differs, start) {
            case (true, nil): start = x
            case (false, let first?):
                if x - first > best.count {
                    best = first...(x - 1)
                }
                start = nil
            default: break
            }
        }
        return best
    }
}
