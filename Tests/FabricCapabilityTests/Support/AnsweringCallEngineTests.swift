import FabricCore
import FabricVoIP
import Testing

/// The engine double of the calls capability tests (`AnsweringCallEngine`): every event stream it hands out ends, so no
/// reader is left parked on a stream nothing feeds, which would keep a scenario's settle or its quit waiting.
@Suite
struct AnsweringCallEngineTests {
    /// A session's events asked for a second time end the stream handed out first (its reader reads the end), the
    /// second stream is the one the session feeds, and ending the session ends it: no stream stays open.
    ///
    /// Breakage (recorded 2026-11-10): with `events(_:)` replacing the earlier continuation without finishing it, two
    /// streams stay open after the second subscription and one after the session ends, so this test fails at once
    /// without reading the earlier stream.
    @Test func answeringEngineEndsTheEarlierStreamWhenASessionsEventsAreAskedAgain() async {
        // Arrange
        let engine = AnsweringCallEngine()
        let session = MediaSessionID(1)
        let first = engine.events(session)

        // Act
        let second = engine.events(session)
        let openWithBoth = engine.openStreams
        var earlierEnded = false
        if openWithBoth == 1 {
            var earlier = first.makeAsyncIterator()
            earlierEnded = await earlier.next() == nil
        }
        engine.connect(session)
        var later = second.makeAsyncIterator()
        let fed = await later.next()
        await engine.end(session)
        let openAfterEnd = withExtendedLifetime((first, second)) { engine.openStreams }

        // Assert
        #expect(openWithBoth == 1)
        #expect(earlierEnded)
        #expect(fed == .connection(.connected))
        #expect(openAfterEnd == 0)
    }
}
