import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The standard support sheet body in every response state.
@MainActor
struct SupportDirectoryGalleryTests {
    /// Delayed skeletons reserve two cards with two non-shimmering rows each.
    @Test(arguments: SupportDirectoryPhase.allCases, ComponentGalleryAppearance.allCases)
    func supportStatesUseTheStandardMeasureAndTwoByTwoSkeleton(_ phase: SupportDirectoryPhase, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 472
        let loading = SupportDirectoryLoadingLook(bars: .secondaryLabelColor, fill: .white, edge: .gray)
        let body = SupportDirectoryContent(phase: phase, loading: loading) {
            Text("Support details").frame(height: 20)
        } cards: {
            ForEach(["Administrator", "Security", "Support page"], id: \.self) { name in
                SupportDirectoryCard(title: name, titleInk: .black, spoken: name, fill: .white, edge: .gray) {
                    SupportDirectoryField {
                        Text(name == "Support page" ? "Site" : "Email")
                    } value: {
                        Text(name == "Support page" ? "support.example.org" : "contact@example.org")
                    } action: {
                        Button(name == "Support page" ? "Open Support Page" : "Send Email") {}
                    }
                }
            }
        }
        let host = NSHostingView(rootView: body.frame(width: width))
        let native = try #require(NSAppearance(named: appearance.appearance))
        host.appearance = native

        // Act
        let ideal = host.fittingSize
        let renderHeight = max(ideal.height, 1)
        let pixels = try #require(ComponentGallery.bitmap(
            size: CGSize(width: width, height: renderHeight), appearance: appearance
        ) { _ in host })

        // Assert
        #expect(pixels.pixelsWide == 944)
        #expect(ideal.width == 472 && SheetShellSize.standard.width == 520)
        switch phase {
        case .waiting:
            #expect(ideal.height == 0)
        case .loading:
            #expect(ideal.height == 116 && SupportDirectorySkeleton.cardCount == 2 && SupportDirectorySkeleton.cardHeight == 52)
            #expect(SupportDirectorySkeleton.shapes.map(\.frame.minY) == [12, 36, 76, 100])
        case .empty:
            #expect(ideal.height == 80)
        case .failed, .offlineEmpty:
            #expect(ideal.height == 20)
        case .results, .offlineCached:
            #expect(ideal.height > 130 && ideal.height <= 360)
        }
    }
}
