import FabricCore
import FabricStore
import FabricTestTime
import Testing

@testable import FabricWork

/// The gate of an owner's requests on the wire (EI 1.34): a retirement's teardown closes it, after which no request
/// starts, and waits a short bound for the requests already out to record their answers.
struct WireGateTests {
    /// Closed while one request is on the wire: a request that had not started is refused, and the close ends as soon as
    /// the request on the wire ended, before its bound, saying every request settled.
    @Test func aClosedGateStartsNothingAndWaitsForTheRequestOnTheWire() async {
        // Arrange
        let time = ManualTimeSource()
        let gate = WireGate()
        let out = IntentID.random()
        let late = IntentID.random()
        let admittedOut = gate.admit(out)

        // Act
        async let closed = gate.close(settlingWithin: .seconds(5), on: time.timeSource)
        await time.continuous.sleepers(atLeast: 1)
        let admittedLate = gate.admit(late)
        gate.leave(out)
        // A late request the gate let through (it must not) leaves as well, so the close ends either way and the
        // expectation below names the fault instead of the wait hanging.
        gate.leave(late)
        let settled = await closed

        // Assert
        #expect(admittedOut)
        #expect(!admittedLate)
        #expect(settled)
        #expect(gate.onWire == 0)
    }

    /// A request still on the wire at the bound does not hold the teardown longer: the close ends at the bound and says
    /// so.
    @Test func aRequestStillOnTheWireAtTheBoundEndsTheWaitThere() async {
        // Arrange
        let time = ManualTimeSource()
        let gate = WireGate()
        _ = gate.admit(IntentID.random())

        // Act
        async let closed = gate.close(settlingWithin: .seconds(5), on: time.timeSource)
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .seconds(5))
        let settled = await closed

        // Assert
        #expect(!settled)
        #expect(gate.isClosed)
    }
}
