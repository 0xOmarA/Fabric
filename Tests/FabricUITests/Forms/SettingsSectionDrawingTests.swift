import AppKit
import FabricUI
import SwiftUI
import Testing

/// The separator shared by the Settings sections used in the app.
@MainActor
struct SettingsSectionDrawingTests {
    /// The rule starts at the leading edge and spans the 496 pt measure, with 24 pt above and below it.
    /// A divider clipped to the control column or stretched to the wider pane fails the ink bounds.
    @Test(arguments: DesignAppearance.allCases)
    func sectionRuleFillsTheSettingsMeasure(appearance: DesignAppearance) throws {
        // Arrange
        let width: CGFloat = 560
        let divider = PrefsSectionDivider().frame(width: width, alignment: .leading)
            .environment(\.fabricContrast, ContrastSetting(appearance))
        let host = NSHostingView(rootView: divider)
        let rowHeight = host.fittingSize.height
        let probe = LabelProbe(appearance: appearance, size: CGSize(width: width, height: rowHeight))
        defer { probe.close() }
        host.frame = probe.sheet.bounds
        probe.sheet.addSubview(host)

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: probe.laidOut()))
        let scale = CGFloat(grid.width) / width
        let background = grid[x: grid.width - 1, y: 0]
        let inkRows = (0..<grid.height).filter { grid[x: grid.width / 2, y: $0].deltaE(to: background) > 2 }
        let firstRow = try #require(inkRows.first)
        let inkColumns = (0..<grid.width).filter { grid[x: $0, y: firstRow].deltaE(to: background) > 2 }

        // Assert
        #expect(inkColumns.first == 0)
        #expect(abs(CGFloat(inkColumns.count) / scale - 496) <= 0.5)
        #expect(abs(CGFloat(firstRow) / scale - 24) <= 0.5)
        #expect(abs(CGFloat(inkRows.count) / scale - 1) <= 0.5)
        #expect(abs(rowHeight - 49) <= 0.5)
    }
}
