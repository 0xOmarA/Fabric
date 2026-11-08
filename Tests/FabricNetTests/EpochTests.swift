import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import Testing

/// Network epochs and yields (ES 1.3.7, backbone 3.3; attacks R1-P11, R2-PERFORMANCE-03, R3-PERFORMANCE-01)
/// on a scripted wire and a manual clock (weaker oracle; the integration suite repeats the wake and
/// interface-change cases through the fault proxy against tuwunel).
struct EpochTests {
    /// A wake cancels a byte-less read at once with `networkChanged`, leaves a read receiving bytes and an
    /// in-flight side effect alone, and flushes the sessions.
    @Test func wakeCancelsBytelessReadsOnly() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let room = try RoomId("!room:fabric.test")
        let messageType = try EventType("m.room.message")
        let observed = await following(fixture) { network in
            let bytelessPoll = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)), scope: fixture.scope,
                    options: fixture.options())
            }
            let poll = await fixture.transport.next()
            let flowing = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            let download = await fixture.transport.next()
            await fixture.settle()
            download.head()
            download.bytes(1_000)
            let sending = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    SendMessage(roomId: room, eventType: messageType, txnId: TransactionId.generate(), content: JSONObject()),
                    scope: fixture.scope, options: fixture.options())
            }
            let send = await fixture.transport.next()

            // Act
            await network.observe(.wake)
            let endings = [download.ending, send.ending]
            poll.respond(status: 200, body: #"{"next_batch":"s1"}"#)
            let pollFailure = await bytelessPoll.value.failure
            download.respond(status: 200, body: #"{"capabilities":{}}"#)
            send.respond(status: 200, body: #"{"event_id":"$e"}"#)
            return EpochObservation(
                byteless: pollFailure, others: endings, flowing: await flowing.value.failure, sent: await sending.value.failure,
                pollEnding: poll.ending)
        }

        // Assert
        #expect(observed.byteless == .connectivity(.networkChanged))
        #expect(observed.pollEnding == .cancelled)
        #expect(observed.others == [.running, .running])
        #expect(observed.flowing == nil)
        #expect(observed.sent == nil)
        #expect(fixture.transport.flushes == 1)
        #expect(await fixture.coordinator.currentEpoch.value == 1)
    }

    /// A read whose bytes stopped more than 5 s before the epoch is treated like a byte-less read.
    @Test func epochCancelsReadWhoseBytesStoppedFiveSecondsAgo() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let failure = await following(fixture) { network in
            let read = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            let exchange = await fixture.transport.next()
            await fixture.settle()
            exchange.head()
            exchange.bytes(500)
            await network.advance(by: .seconds(6))

            // Act
            await network.observe(.wake)
            exchange.respond(status: 200, body: #"{"next_batch":"s1"}"#)
            return await read.value.failure
        }

        // Assert
        #expect(failure == .connectivity(.networkChanged))
    }

    /// A primary-interface change advances the epoch after 2 s without further changes; returning to the
    /// interface the burst started from within those 2 s is no change.
    @Test func interfaceChangeIsDebouncedAndReturnWithinBurstIsNoChange() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let epochs = await following(fixture) { network -> [Int] in
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))

            // Act
            await network.observe(.pathSatisfied(PrimaryInterface(name: "utun3")))
            await network.advance(by: .seconds(1))
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            await network.advance(by: .seconds(3))
            let afterReturn = await fixture.coordinator.currentEpoch.value
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en1")))
            await network.advance(by: .milliseconds(1_900))
            let beforeSettled = await fixture.coordinator.currentEpoch.value
            await network.advance(by: .milliseconds(200))
            return [afterReturn, beforeSettled, await fixture.coordinator.currentEpoch.value]
        }

        // Assert
        #expect(epochs == [0, 0, 1])
    }

    /// Path updates within 2 s of a wake fold into the wake's epoch; a restoration later is its own epoch.
    @Test func wakeFoldsPathUpdatesOfItsFirstTwoSeconds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let epochs = await following(fixture) { network -> [Int] in
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))

            // Act
            await network.observe(.wake)
            await network.observe(.pathUnsatisfied)
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en1")))
            await network.advance(by: .seconds(5))
            let afterWake = await fixture.coordinator.currentEpoch.value
            await network.observe(.pathUnsatisfied)
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en1")))
            await network.advance(by: .seconds(3))
            return [afterWake, await fixture.coordinator.currentEpoch.value]
        }

        // Assert
        #expect(epochs == [1, 2])
    }

    /// A yield cancels the account's `/sync` request that has no response byte, whatever its profile, and
    /// leaves one receiving bytes to finish (backbone 3.3, attack R3-PERFORMANCE-10).
    @Test func yieldCancelsBytelessSyncAndFinishesFlowingSync() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let byteless = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        _ = await fixture.transport.next()
        await fixture.settle()

        // Act
        let cancelledByteless = await fixture.coordinator.cancelRequestsWithoutResponseBytes(of: fixture.account, in: .sync)
        let bytelessFailure = await byteless.value.failure
        let token = try SyncToken("s1")
        let flowing = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(since: token, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let flowingExchange = await fixture.transport.next()
        await fixture.settle()
        flowingExchange.head()
        let cancelledFlowing = await fixture.coordinator.cancelRequestsWithoutResponseBytes(of: fixture.account, in: .sync)
        flowingExchange.respond(status: 200, body: #"{"next_batch":"s2"}"#)
        let flowingFailure = await flowing.value.failure

        // Assert
        #expect(cancelledByteless == 1)
        #expect(bytelessFailure == .cancelled)
        #expect(cancelledFlowing == 0)
        #expect(flowingFailure == nil)
    }

    /// Received bytes of a request are published under its trace, so the sync engine reports them as liveness
    /// (backbone 6.4, attack R1-P2).
    @Test func receivedBytesArePublishedByTrace() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let options = fixture.options()
        let counts = fixture.coordinator.progress.receivedBytes(of: options.trace)
        let sync = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: options)
        }
        let exchange = await fixture.transport.next()

        // Act
        exchange.head()
        exchange.bytes(4_096)
        var iterator = counts.makeAsyncIterator()
        let first = await iterator.next()
        exchange.respond(status: 200, body: "{}")
        _ = await sync.value

        // Assert
        #expect(first?.total == 4_096)
        #expect(first?.trace.id == options.trace)
    }

    /// A request that ends without a response byte publishes no total under its trace, so the first total a subscriber
    /// sees is the next attempt's. A cancelled byte-less `/sync` used to publish a final total of 0, which the sync
    /// engine forwarded as received bytes: the watchdog took every restart of a silent long poll for progress and never
    /// reported `syncStalled` (PN 1.10.2, backbone 6.4).
    @Test func bytelessRequestThatEndsPublishesNoTotal() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let options = fixture.options()
        let counts = fixture.coordinator.progress.receivedBytes(of: options.trace)
        let byteless = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: options)
        }
        _ = await fixture.transport.next()
        await fixture.settle()

        // Act
        _ = await fixture.coordinator.cancelRequestsWithoutResponseBytes(of: fixture.account, in: .sync)
        _ = await byteless.value
        let first = fixture.start("test.firstTotal") { () -> Int? in
            var iterator = counts.makeAsyncIterator()
            return await iterator.next()?.total
        }
        await fixture.settle()
        let flowing = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 1)), scope: fixture.scope, options: options)
        }
        let exchange = await fixture.transport.next()
        exchange.head()
        exchange.bytes(512)
        let firstTotal = await first.value
        exchange.respond(status: 200, body: "{}")
        _ = await flowing.value

        // Assert
        #expect(firstTotal == 512)
    }
}

/// What the wake test saw.
private struct EpochObservation: Sendable {
    /// The byte-less poll's failure.
    let byteless: NetworkFailure?
    /// The endings of the flowing read and the send right after the wake.
    let others: [ScriptedEnding]
    /// The flowing read's failure.
    let flowing: NetworkFailure?
    /// The send's failure.
    let sent: NetworkFailure?
    /// How the poll's exchange ended.
    let pollEnding: ScriptedEnding
}
