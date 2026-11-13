import FabricAppRole
import FabricCore
import FabricVoIP
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// The suite bundle's call line (`the suite's call: \(cases: outcome)`, AppComposition) names the outcome and hides the
/// room it placed the call in (requirement 8, "Logging"; backbone 7.2).
struct SuiteCallLogTests {
    /// A placed call's outcome shows `placed(CallKey)`: the room and the call ID it holds never appear in clear.
    @Test func placedCallLineHidesTheRoom() async throws {
        // Arrange
        let outcome = CallStartOutcome.placed(CallKey(room: try RoomId("!planted-room-6W:example.org"), call: try CallID("planted-call-6W")))

        // Act
        let lines = await LogTap.listen { tap in
            Log.voip.notice("the suite's call: \(cases: outcome)")
            return tap.records.filter { $0.category == .voip && $0.text.hasPrefix("the suite's call: placed") }
        }

        // Assert
        #expect(lines.map(\.publicText) == ["the suite's call: placed(CallKey)"])
    }
}
#endif
