import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// `e2ee.reRequestKeys` (EI 1.22): when another own cross-signed device appears for a device that holds unreadable
/// history, every such session is asked for once, in batches of at most `inFlight` unsent requests, never all at once.
@Suite(.scratchDirectory)
struct KeyReRequestJobTests {
    /// Sixty sessions stay unreadable on a lone device, which asks for none. A cross-signed own device appears: the pass
    /// opens 25 requests, waits while they are unsent, opens 25 more once they went out, then the last 10, and ends;
    /// every session has exactly one request and no chunk opened more than 25.
    @Test func aNewTrustedOwnDeviceGetsEverySessionAskedOnceInBoundedBatches() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        var sessions: [FabricCore.MegolmSessionId] = []
        for index in 0..<60 {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            let refs = try await unit.events(["$event\(index):fabric.test"], from: bob, session: &outbound)
            _ = try await unit.decrypt(refs)
            sessions.append(try MegolmSessionIdText.of(initial))
        }
        let unasked = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        try await unit.write { txn throws(StoreFailure) in
            let before = try KeyReRequests.askable(of: own, in: txn)
            try identity.install([phone], in: &txn)
            try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: own, in: txn), in: &txn)
        }
        let job = KeyReRequestJob(device: own, creator: unit.creator, policy: .ownDevices)

        // Act
        var opened: [Int] = []
        var heldBack = 0
        for _ in 0..<10 {
            let planning = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let budget) = planning else {
                let passOpen = try await unit.read { snapshot throws(StoreFailure) in
                    !(try JobMarks.next(job: KeyReRequestJob.name, limit: 1, in: snapshot)).isEmpty
                }
                guard passOpen else {
                    break
                }
                heldBack += 1
                let all = sessions
                try await unit.write { txn throws(StoreFailure) in
                    for session in all {
                        if case .found(let request) = try KeyRequestStore.request(for: session, in: txn), request.state == .pending {
                            try KeyRequestStore.setState(.sent, of: session, in: &txn)
                        }
                    }
                }
                continue
            }
            let before = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(budget, in: &txn) }
            let after = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
            opened.append(after - before)
        }
        let rows = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot) }
        let marked = try await unit.read { snapshot throws(StoreFailure) in try JobMarks.next(job: KeyReRequestJob.name, limit: 1, in: snapshot) }

        // Assert
        #expect(unasked == 0, "a lone device asks for nothing")
        #expect(opened == [25, 25, 10, 0])
        #expect(heldBack == 2, "the pass waits twice while 25 requests are unsent")
        #expect(rows.count == 60)
        #expect(Set(rows.map(\.requestID)).count == 60)
        #expect(marked.isEmpty, "the pass ended")
    }
}
