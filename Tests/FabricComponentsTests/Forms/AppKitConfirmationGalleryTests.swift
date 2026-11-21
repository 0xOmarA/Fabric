import AppKit
import FabricComponents
import Testing

/// The native delete confirmation keeps its preview and action frames aligned as the question and message wrap.
@MainActor
struct AppKitConfirmationGalleryTests {
    /// The same measured presentation takes a short or wrapped message and caps a very long preview.
    @Test(arguments: ComponentGalleryAppearance.allCases, [18.0, 44.0])
    func previewCapsLongMessagesAndKeepsBothActionsBelow(appearance: ComponentGalleryAppearance, question: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let card = NSView(frame: CGRect(x: 0, y: 0, width: 520, height: 0))
        card.appearance = native
        let cancel = CGSize(width: 100, height: 36)
        let confirm = CGSize(width: 92, height: 36)

        // Act
        let short = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, messageHeight: 18, cancellation: cancel, confirmation: confirm)
        let wrapped = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, messageHeight: 54, cancellation: cancel, confirmation: confirm)
        let long = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, messageHeight: 250, cancellation: cancel, confirmation: confirm)
        card.setFrameSize(CGSize(width: card.bounds.width, height: long.height))

        // Assert
        #expect(long.title == CGRect(x: 28, y: 20, width: 428, height: 26))
        #expect(long.sentence == CGRect(x: 28, y: 58, width: 464, height: question))
        #expect(long.preview == CGRect(x: 28, y: 74 + question, width: 464, height: 112))
        #expect(long.close == CGRect(x: 464, y: 19, width: 28, height: 28))
        #expect(long.portrait == CGRect(x: 44, y: 87 + question, width: 20, height: 20))
        #expect(long.message == CGRect(x: 72, y: 108 + question, width: 404, height: 66))
        #expect(long.cancel == CGRect(x: 288, y: 210 + question, width: 100, height: 36))
        #expect(long.delete == CGRect(x: 400, y: 210 + question, width: 92, height: 36))
        #expect(card.bounds.size == CGSize(width: 520, height: 270 + question))
        #expect(wrapped.height - short.height == 36)
        #expect(long.height - wrapped.height == 12)
    }
}
