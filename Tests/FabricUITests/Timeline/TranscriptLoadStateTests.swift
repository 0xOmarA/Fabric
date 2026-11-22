import FabricPresentation
import FabricUI
import Testing

/// A conversation with no row to show is never a blank pane (owner, 2026-11-22): it says its messages are loading
/// while its model can still bring rows or waits for the first ones, and says they could not be loaded, with Retry,
/// once the request that would bring them failed. A transcript with rows, the thread card and a linked message's status
/// keep their own words.
struct TranscriptLoadStateTests {
    /// Fails if any empty conversation state is left blank, if the state covers rows, the thread card or a jump, or if an
    /// invitation with nothing to bring says it is loading.
    @Test(arguments: [TimelineSlot.conversation, .searchPreview])
    func anEmptyTranscriptSaysItIsLoadingOrThatLoadingFailed(_ slot: TimelineSlot) {
        // Arrange
        let olders: [OlderRows] = [.coming, .none, .failed]

        // Act
        let empty = olders.map { TranscriptLoadState.of(slot: slot, showsRows: false, jumping: false, older: $0) }
        let withRows = olders.map { TranscriptLoadState.of(slot: slot, showsRows: true, jumping: false, older: $0) }
        let jumping = olders.map { TranscriptLoadState.of(slot: slot, showsRows: false, jumping: true, older: $0) }
        let thread = olders.map { TranscriptLoadState.of(slot: .thread, showsRows: false, jumping: false, older: $0) }
        let notMember = olders.map { TranscriptLoadState.of(slot: slot, showsRows: false, jumping: false, older: $0, arrivals: false) }

        // Assert
        #expect(empty == [.waiting, .waiting, .failed])
        #expect(withRows == [.hidden, .hidden, .hidden])
        #expect(jumping == [.hidden, .hidden, .hidden])
        #expect(thread == [.hidden, .hidden, .hidden])
        #expect(notMember == [.waiting, .hidden, .failed])
    }
}
