import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Testing

/// Exercise the encrypted counterpart used in deterministic tests against an actual homeserver.
struct PeerInteropTests {
    @Test func rotatedSessionsReuseTheDeviceChannel() async throws {
        let (alice, bob, room) = try await Self.pair()
        for number in 1...10 {
            if number == 6 {
                await alice.rotate(room)
            }
            try await alice.send(text: "m\(number)", in: room)
            if number == 5 || number == 10 {
                try await bob.sync()
            }
        }
        let bodies = await bob.messages(in: room).filter {
            if case .decrypted = $0.outcome { true } else { false }
        }.compactMap(\.body)
        let received = await bob.counts
        let sent = await alice.counts
        #expect(bodies == (1...10).map { "m\($0)" })
        #expect(received.decrypted == 10)
        #expect(received.decryptionFailures == 0)
        #expect(received.roomKeysReceived == 2)
        #expect(received.olmSessionsCreated == 1)
        #expect(received.waiting == 0)
        #expect(sent.megolmSessionsCreated == 2)
        #expect(sent.roomKeysSent == 2)
        #expect(sent.olmSessionsCreated == 1)
        #expect(sent.oneTimeKeysClaimed == 1)
        #expect(sent.rejectedDevices == 0)
    }

    @Test func verifiedPeersDecryptBothMessagesWhenTheHeldKeyArrives() async throws {
        let (alice, bob, room) = try await Self.pair()
        let id = try await alice.requestVerification(of: bob.userId, device: bob.deviceId, at: ServerInstant(milliseconds: 1_700_000_000_000))
        try await bob.sync()
        try await bob.acceptVerification(id)
        try await alice.sync()
        try await alice.startSas(id)
        for peer in [bob, alice, bob, alice] {
            try await peer.sync()
        }
        let aliceCodes = await alice.verification(id)?.phase
        let bobCodes = await bob.verification(id)?.phase
        try await alice.confirmSas(id)
        try await bob.confirmSas(id)
        for peer in [alice, bob, alice] {
            try await peer.sync()
        }
        try await alice.send(text: "held 1", in: room, roomKey: .held)
        try await alice.send(text: "held 2", in: room, roomKey: .held)
        try await bob.sync()
        let before = await bob.counts
        let shared = try await alice.shareHeldRoomKeys(in: room)
        try await bob.sync()
        let after = await bob.counts
        let first = await alice.verification(id)?.phase
        let second = await bob.verification(id)?.phase
        #expect(first == .verified(PeerSasVerified(deviceKey: bob.signingKey, masterKey: nil)))
        #expect(second == .verified(PeerSasVerified(deviceKey: alice.signingKey, masterKey: nil)))
        guard case .comparing(let codes) = aliceCodes else {
            Issue.record("Alice never received verification codes")
            return
        }
        #expect(codes.decimals != nil)
        #expect(codes.emoji != nil)
        #expect(bobCodes == aliceCodes)
        for counts in [await alice.counts, after] {
            #expect(counts.verificationSent == 5)
            #expect(counts.verificationReceived == 5)
            #expect(counts.verificationIgnored == 0)
        }
        #expect(before.decrypted == 0)
        #expect(before.waiting == 2)
        #expect(shared == 1)
        #expect(after.decrypted == 2)
        #expect(after.waiting == 0)
    }

    private static func pair(test: String = #function) async throws -> (InProcessPeer, InProcessPeer, RoomId) {
        let tenant = try await ServerFarm.shared.tenant(test: test)
        func register(_ prefix: String) async throws -> InProcessPeer {
            let account = try await tenant.registerUser(prefix: prefix)
            return try InProcessPeer(
                connection: TenantConnection(tenant: tenant, account: account),
                credentials: PeerCredentials(
                    userId: account.userID, deviceId: account.deviceID, accessToken: AccessToken(account.accessToken)))
        }
        let alice = try await register("alice")
        let bob = try await register("bob")
        try await alice.uploadKeys(oneTimeKeys: 3)
        try await bob.uploadKeys(oneTimeKeys: 3)
        let room = try await alice.createRoom(inviting: [bob.userId])
        try await bob.sync()
        try await bob.join(room)
        try await bob.sync()
        try await alice.sync()
        return (alice, bob, room)
    }
}

private struct TenantConnection: PeerConnection {
    let tenant: TestTenant
    let account: TestAccount

    func exchange(_ request: ServerRequest) async -> ServerReply {
        guard let method = FabricTestHarness.HTTPMethod(rawValue: request.method.rawValue) else {
            return .failed(.connectionLost)
        }
        let query = Dictionary(request.query.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        do {
            var body: JSONValue?
            if case .parsed(let document) = request.body.json {
                body = try document.root.value()
            }
            let answer = try await tenant.request(
                RawAdminRequest(method: method, path: request.path, query: query, body: body), as: account)
            return .answered(
                DeliveredAnswer(
                    status: answer.status, headers: ResponseHeaders(fields: []), body: Array(answer.body),
                    serverDate: .unknown(.notReportedByServer)))
        } catch {
            return .failed(.connectionLost)
        }
    }
}
