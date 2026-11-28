import AppKit
import FabricUI
import Testing

/// Ring cards that show at once each keep a slot of their own (DESIGN.md 3.25.3): a second call that rings while the
/// first card still slides in takes a slot, and the cards are placed again in room order.
struct RingStackTests {
    /// A card placed again while its entry slide runs has the slide aimed at its new slot, and where the slide leaves it
    /// the card moves to that slot (C-294: in two runs of three the slide ended where it began, so both cards sat at one
    /// origin and one call and both of its buttons were hidden for the whole ring). A placement after the slide ended is
    /// a plain move.
    /// Mistake: the slide ending at the slot the card had when it first showed; a running slide left aimed at the old
    /// slot; a later placement treated as a slide.
    @Test func aCardPlacedAgainWhileItSlidesInEndsInItsNewSlot() {
        // Arrange
        let slotZero = CGPoint(x: 200, y: 200)
        let slotOne = CGPoint(x: 200, y: 332)
        var placement = RingCardPlacement()
        let firstPlacementSlides = placement.place(at: slotZero)
        placement.startSlide(moving: true)

        // Act
        let aimsTheSlide = placement.place(at: slotOne)
        let afterSlide = placement.endSlide(at: slotZero)
        let laterMoveSlides = placement.place(at: CGPoint(x: 200, y: 464))
        let settled = placement.endSlide(at: CGPoint(x: 200, y: 464))

        // Assert
        #expect(!firstPlacementSlides)
        #expect(aimsTheSlide)
        #expect(afterSlide == slotOne)
        #expect(!laterMoveSlides)
        #expect(settled == nil)
    }
}
