import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The progress meter and the progress list row: the meter fills exactly its share from the leading edge, and a row is
/// one line when it has nothing under its title.
@MainActor
struct ProgressListGalleryTests {
    /// A meter at 43% fills the leading 43% of its width with the fill colour and leaves the rest as track, in every
    /// appearance; the picture goes to `FABRIC_SYNC_GALLERY` when it is set.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theMeterFillsItsShareFromTheLeadingEdge(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: ProgressMeterMetrics.pageHeight)
        let meter = ProgressMeter(
            fraction: 0.43, height: ProgressMeterMetrics.pageHeight, track: Color(nsColor: .systemGray), fill: Color(nsColor: .systemRed),
            label: "History")

        // Act
        let bitmap = try #require(
            ComponentGallery.bitmap(size: size, appearance: appearance) { _ in NSHostingView(rootView: meter.frame(width: size.width)) })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SYNC_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: "progress-meter-\(appearance.appearance.rawValue).png"))
        }
        let middle = bitmap.pixelsHigh / 2
        let filled = try #require(bitmap.colorAt(x: 100, y: middle)?.usingColorSpace(.sRGB))
        let track = try #require(bitmap.colorAt(x: 300, y: middle)?.usingColorSpace(.sRGB))
        let edge = (0..<bitmap.pixelsWide).last { x in
            guard let pixel = bitmap.colorAt(x: x, y: middle)?.usingColorSpace(.sRGB) else {
                return false
            }
            return pixel.redComponent - pixel.greenComponent > 0.3
        }

        // Assert
        #expect(filled.redComponent - filled.greenComponent > 0.3)
        #expect(abs(track.redComponent - track.greenComponent) < 0.1)
        #expect(edge.map { abs($0 - 172) <= 2 } == true, "the fill ends at x \(String(describing: edge)) of 400 pixels")
    }

    /// A row with only a title and a status is one line of 28 pt and its 4 pt foot; a row with a meter and a detail grows
    /// under the title, and its status stays on the title's line at the trailing edge.
    @Test func aRowGrowsOnlyForTheSlotsItHas() throws {
        // Arrange
        let width: CGFloat = 400
        let plain = ProgressListRow(
            title: { Text("Design reviews").lineLimit(1) }, status: { Text("Done") }, meter: nil as (() -> EmptyView)?,
            detail: nil as (() -> EmptyView)?, action: nil as (() -> EmptyView)?)
        let growing = ProgressListRow(
            title: { Text("Design reviews").lineLimit(1) }, status: { Text("43%") },
            meter: { ProgressMeter(fraction: 0.43, track: .gray, fill: .red, label: "Design reviews") },
            detail: { Text("120 messages on this Mac, about 160 left.") }, action: nil as (() -> EmptyView)?)

        // Act
        let plainHeight = NSHostingController(rootView: plain.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 400)).height
        let growingHeight = NSHostingController(rootView: growing.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 400)).height

        // Assert
        #expect(plainHeight == ProgressListRowMetrics.lineHeight + ProgressListRowMetrics.bottomInset)
        #expect(growingHeight > plainHeight + ProgressMeterMetrics.rowHeight + 10)
    }
}
