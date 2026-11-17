import FabricPresentation
import FabricStrings
import Testing

@testable import FabricUI

/// The Files tab's item menu offers only what the item can take (DESIGN.md 3.26.3, 3.8.5): Copy Image for an image
/// alone, Forward… only while a conversation qualifies, Open in Quick Look for a document alone (a photo or a video
/// opens in the media viewer, C71), and the rest for every kind, in the menu's order; the bar holds Forward… on the same
/// condition.
@MainActor
struct FilesMenuActionTests {
    /// Each kind with and without a conversation to forward to.
    @Test func menuOffersCopyImageForImagesAndForwardWhileAConversationQualifies() {
        // Arrange
        let kinds: [MediaKind] = [.image, .video, .audio, .file]

        // Act
        let reachable = kinds.map { FilesMenuAction.offered(for: $0, canForward: true) }
        let unreachable = kinds.map { FilesMenuAction.offered(for: $0, canForward: false) }

        // Assert
        #expect(reachable[0] == [.save, .copyImage, .copyLink, .forward, .showInConversation])
        #expect(reachable[1] == [.save, .copyLink, .forward, .showInConversation])
        #expect(reachable.dropFirst(2).allSatisfy { $0 == [.openInQuickLook, .save, .copyLink, .forward, .showInConversation] })
        #expect(unreachable[0] == [.save, .copyImage, .copyLink, .showInConversation])
        #expect(unreachable[1] == [.save, .copyLink, .showInConversation])
        #expect(unreachable.dropFirst(2).allSatisfy { $0 == [.openInQuickLook, .save, .copyLink, .showInConversation] })
        #expect(FilesMenuAction.allCases.map(\.name) == [
            L10n.filesTabOpenInQuickLook(), L10n.filesTabSave(), L10n.filesTabCopyImage(), L10n.actionCopyLink(), L10n.actionsMenuForward(),
            L10n.filesTabShowInConversation(),
        ])
        #expect(FilesItemAction.offered(canForward: true) == [.save, .forward, .showInConversation, .more])
        #expect(FilesItemAction.offered(canForward: false) == [.save, .showInConversation, .more])
    }
}
