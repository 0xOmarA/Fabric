import AppKit
@testable import FabricComponents
import SwiftUI
import Testing

/// A sheet whose actions sit in its body passes no footer, as the recovery key sheet does with Later and I Saved It.
@MainActor
@Suite
struct SheetShellEmptyFooterTests {
    /// Mistake: an empty footer still laid out its row, the gap above it and its spacer, so the recovery key sheet ended
    /// in about 85 pt of empty sheet under Later and I Saved It (N28M-27). Two sheets holding the same heights in all:
    /// one with a 40 pt row at the end of its body and no footer, one with that row as its footer. The second is taller
    /// by the footer's gap alone, so the first ends at its body.
    @Test func anEmptyFooterTakesNoRoom() {
        // Arrange
        let inBody = FormSheetHostingController(rootView: Self.sheet(body: 140, footer: nil), title: "In body")
        let inFooter = FormSheetHostingController(rootView: Self.sheet(body: 100, footer: 40), title: "In footer")

        // Act
        let heights = (body: inBody.sheetFittingSize.height, footer: inFooter.sheetFittingSize.height)

        // Assert
        #expect(heights.body > 140, "\(heights)")
        #expect(abs(heights.footer - heights.body - SheetShellMetrics.dialogFooterGap) < 0.5, "\(heights)")
    }

    /// A standard dialog sheet whose body is `body` pt tall, with a footer `footer` pt tall, or none.
    static func sheet(body: CGFloat, footer: CGFloat?) -> AnyView {
        if let footer {
            return AnyView(SheetShell("Sheet", size: .standard) {
                Text(verbatim: "Sheet")
            } close: {
                EmptyView()
            } content: {
                Color.clear.frame(height: body)
            } footer: {
                Color.clear.frame(width: 80, height: footer)
            })
        }
        return AnyView(SheetShell("Sheet", size: .standard) {
            Text(verbatim: "Sheet")
        } close: {
            EmptyView()
        } content: {
            Color.clear.frame(height: body)
        } footer: {
            EmptyView()
        })
    }
}
