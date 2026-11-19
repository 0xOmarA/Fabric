import AppKit
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Encrypted history behind a gap, read through the production timeline view (ES 1.8.5; EI 1.20 "every path"), against
/// tuwunel with Bob's nio building every Megolm session: the pages the view asks for go through a settlement over the
/// engine owner's decryption service, as the lease's controller wires it.
@Suite(.scratchDirectory)
struct TimelineGapEncryptedUITests {
    /// Bob sends 40 messages Alice gets the keys of, then 25 whose key he withholds from her device, while her engine is
    /// stopped; her next sync gives the 20 newest with a gap above them, behind which lie the 40 and 5 of the withheld.
    /// Reading up through the view brings all 65 by itself: the 40 decrypt, and every withheld one shows as an
    /// unreadable row that carries why, none left waiting.
    @Test func encryptedHistoryBehindAGapDecryptsOrSaysWhy() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            var readable: [EventId] = []
            for index in 0..<40 {
                readable.append(try await bob.sendText("paged \(index)", to: room))
            }
            let withheld = try await bob.sendWithheld(
                (0..<25).map { "withheld \($0)" }, perSession: 25, to: room, withholdingFrom: fixture.net.alice.deviceID, of: fixture.alice
            ).map(\.event)
            let newest = try #require(withheld.last)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(newest, in: room, snapshot) }
            let settlement = FetchedEventSettlement(account: fixture.alice, payloads: DecryptionPayloads(decryption: owner.crypto.decryption))
            let time = fixture.net.clocks.timeSource
            let sender = fixture.net.coordinator
            let account = fixture.net.account
            let controller = PaginationController(
                exchange: PageExchange(sender: sender, account: account, writer: owner.writer, settlement: settlement, anomalies: RoomAnomalies(kinds: owner.kinds), time: time),
                readers: owner.readers,
                focus: ContextLoader(sender: sender, account: account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time),
                threads: ThreadLoader(sender: sender, account: account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time))

            // Act
            let rows = await EncryptedGapRead.run(owner: owner, controller: controller, account: account, me: fixture.alice, room: room)
            await bob.stop()

            // Assert
            let sent = readable + withheld
            #expect(rows.gapsAtStart >= 1)
            #expect(rows.gapsAtEnd == 0)
            #expect(rows.order.filter { sent.contains($0) } == sent)
            #expect(readable.map { rows.kinds[$0].map { "\($0)" } ?? "absent" } == readable.map { _ in "readable" })
            #expect(withheld.allSatisfy { rows.kinds[$0] == .unreadableWithReason })
            await owner.release()
        }
    }
}

/// How a message row showed.
enum EncryptedRowKind: Sendable, Equatable {
    /// Decrypted: a message or media row, shown or held behind Show Message as from an unverified device.
    case readable
    /// An unreadable row with its reason.
    case unreadableWithReason
    /// Still waiting for its decryption.
    case waiting
    /// Anything else.
    case other
}

/// What the view showed after reading up.
struct EncryptedGapRows: Sendable {
    /// Gap rows when the room opened.
    let gapsAtStart: Int
    /// Gap rows at the end.
    let gapsAtEnd: Int
    /// The event rows in order.
    let order: [EventId]
    /// Each event row's kind.
    let kinds: [EventId: EncryptedRowKind]
}

/// Opens the room in the view and reads up until the room's start.
@MainActor
enum EncryptedGapRead {
    /// Reads `room` up through a view over `owner`'s store paging through `controller`.
    static func run(owner: EngineOwner, controller: PaginationController, account: AccountKey, me: UserId, room: RoomId) async -> EncryptedGapRows {
        let harness = TimelineUIHarness(readers: owner.readers, feed: owner.feed, pagination: PaginationSource(controller), account: account, me: me, room: room)
        defer { harness.close() }
        await harness.run { !harness.shownEvents.isEmpty && harness.scheduler.state == .paused && harness.model.queryTasks <= 1 }
        let gapsAtStart = harness.shownGaps
        for _ in 0..<60 {
            for _ in 0..<200 {
                await harness.run {
                    let loading = if case .loading = harness.model.backward { true } else { false }
                    return !loading && harness.timeline.gapRequestsInFlight == 0 && harness.model.queryTasks <= 1
                    && !harness.timeline.isPreparingRows && harness.scheduler.state == .paused
                }
                // At rest only once the window shows the store's latest version: a page's commit and the frame it asks
                // for are not one step.
                guard let latest = try? await owner.readers.read({ _ throws(StoreFailure) in () }).version else {
                    break
                }
                if case .loaded(let loaded) = harness.model.content, loaded.version >= latest {
                    break
                }
                await harness.run {
                    if case .loaded(let loaded) = harness.model.content { loaded.version >= latest } else { false }
                }
            }
            if case .loaded(let loaded) = harness.model.content, case .boundary = loaded.output.older, harness.shownGaps == 0 {
                break
            }
            harness.scrollUpOneScreen()
        }
        var order: [EventId] = []
        var kinds: [EventId: EncryptedRowKind] = [:]
        for item in harness.timeline.displayed {
            guard let event = item.shownEvent else {
                continue
            }
            order.append(event)
            kinds[event] =
                switch item.content {
                // Bob's nio device is not cross-signed, so its decrypted messages are held behind Show Message
                // (`UnverifiedDeviceHold`): decrypted all the same.
                case .message, .media, .fromUnverifiedDevice: .readable
                case .undecryptable: .unreadableWithReason
                case .awaitingDecryption: .waiting
                default: .other
                }
        }
        return EncryptedGapRows(gapsAtStart: gapsAtStart, gapsAtEnd: harness.shownGaps, order: order, kinds: kinds)
    }
}
