import FabricCore
import FabricNet
@testable import FabricRuntime
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// What the process's conditions tell the work engines and the owner's loops of the network (backbone 4.6; L-2): the
/// path's return, a wake, and a change of the satisfied path's primary interface (a VPN connecting, Wi-Fi to Ethernet),
/// which before 2026-11-16 was folded into "still satisfied" and reached nobody.
struct ProcessConditionsNetworkTests {
    /// The first satisfied report names the interface and changes nothing; a new interface while satisfied is a network
    /// change, the same one again is nothing; a loss and a return are path changes, the return not a network change
    /// though its interface differs; a wake is a wake.
    @Test func aNewPrimaryInterfaceWhileSatisfiedIsANetworkChange() async {
        // Arrange
        let time = ManualTimeSource()
        let conditions = ProcessConditions()
        let heard = Heard()
        let stream = conditions.subscribe()
        let listening = time.activity.root("test.conditions") { await heard.follow(stream) }
        let en0 = PrimaryInterface(name: "en0")
        let utun3 = PrimaryInterface(name: "utun3")

        // Act
        for event: SystemEvent in [.path(.satisfied(en0)), .path(.satisfied(utun3)), .path(.satisfied(utun3)), .path(.unsatisfied), .path(.satisfied(en0)), .didWake] {
            conditions.record(event)
        }
        await time.settle()
        listening.cancel()
        await listening.value

        // Assert
        #expect(heard.all == [.networkChanged, .path(.unsatisfied), .path(.satisfied), .wake])
    }
}

/// The condition changes a subscription heard, in order.
private final class Heard: Sendable {
    /// The changes so far.
    private let state = Mutex<[WorkConditionEvent]>([])

    /// The changes so far.
    var all: [WorkConditionEvent] {
        state.withLock { $0 }
    }

    /// Records every change of `stream` until the task is cancelled.
    func follow(_ stream: TrackedStream<WorkConditionEvent>) async {
        for await event in stream {
            state.withLock { $0.append(event) }
        }
    }
}
