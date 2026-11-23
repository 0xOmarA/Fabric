import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Identical wording and URLs cannot collapse acknowledged policies into one selection.
@MainActor
struct AcknowledgementListGalleryTests {
    /// Two policies share a label, but their rows and acceptance require two identities.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func identicalLabelsKeepEveryRequiredAcknowledgement(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let first = Policy(id: "privacy-1")
        let second = Policy(id: "community-1")
        let offered = [first, second]
        let selected = Binding<Set<String>>.constant([first.id])
        let host = NSHostingController(rootView: AcknowledgementList(offered, selection: selected) { policy, _ in
            Text(policy.label).frame(height: 20)
        })
        let expected = CGSize(width: 180, height: 44)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: expected, appearance: appearance) { _ in host.view })
        let afterOne = AcknowledgementListLayout.allAgreed(offered, selection: [first.id])
        let afterBoth = AcknowledgementListLayout.allAgreed(offered, selection: [first.id, second.id])
        let afterVersionChange = AcknowledgementListLayout.allAgreed([first, Policy(id: "community-2")], selection: [first.id, second.id])

        // Assert
        #expect(image.pixelsHigh == 88)
        #expect(host.sizeThatFits(in: expected).height == 44)
        #expect(!afterOne && afterBoth && !afterVersionChange)
    }
}

/// Any distinct policy can happen to use the same translated name.
private struct Policy: Identifiable {
    /// The policy identity and version.
    let id: String
    /// The duplicated translated name.
    let label = "Example Terms"
}
