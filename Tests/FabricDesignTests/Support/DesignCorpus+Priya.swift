import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricWork

/// Row 16 (DESIGN.md 5.2): the encrypted DM with Priya Nair, whose peer publishes a cross-signing identity before she
/// opens it, so Fabric pins it on first sight; Noor verifies her by SAS through the window's verification sheet
/// (G-PEER-SAS's peer, the v2 MAC over her device and master keys); on Wednesday morning her peer publishes a new
/// identity (a reset, which the world's `POST /keys/device_signing/upload` takes with the password stage), Fabric sees
/// the verified identity changed, and Noor's next send in the DM is blocked by the trust policy until she acknowledges
/// it (C69).
extension DesignCorpus {
    /// Noor's message the trust policy blocks.
    nonisolated static let blockedText = "Did you just reset your keys?"

    /// Row 16's steps: the DM and Priya's verification on Monday afternoon, two messages on Tuesday, the reset and the
    /// blocked send on Wednesday.
    func priyaDirectSteps() -> [CorpusStep] {
        let setUp = action(at: CorpusTime.monday(hour: 15, minute: 45)) { corpus in
            let priya = try await corpus.peer(.priya)
            try await priya.publishCrossSigning()
            let room = try await priya.createRoom(inviting: [try corpus.user(.noor)], encrypted: true)
            corpus.manifest.rooms[.priyaDirect] = room
            try await corpus.setDisplayName(of: .priya, in: room)
            try await corpus.noorAccepts(room)
            try await corpus.markDirect(room, with: .priya)
            corpus.manifest.expect(.encrypted(room), for: .priyaDirect)
            corpus.manifest.expect(.direct(room), for: .priyaDirect)
            corpus.manifest.expect(.member(try corpus.user(.priya), named: CorpusPerson.priya.displayName, in: room), for: .priyaDirect)
            corpus.manifest.made(.priyaDirect)
        }
        let verify = action(at: CorpusTime.monday(hour: 15, minute: 47)) { corpus in
            let user = try corpus.user(.priya)
            try await corpus.settleIdentity(of: user, "Priya's identity pinned on first sight") { $0 == .pinned }
            try await corpus.verifyBySas(.priya)
            corpus.manifest.made(.priyaVerified)
        }
        let lines = [
            CorpusLine(from: .priya, at: CorpusTime.tuesday(hour: 11, minute: 0), text: "Can you look at the onboarding copy today?"),
            CorpusLine(from: .noor, at: CorpusTime.tuesday(hour: 11, minute: 5), text: "Yes, after lunch."),
        ]
        let reset = action(at: CorpusTime.wednesday(hour: 9, minute: 45)) { corpus in
            let user = try corpus.user(.priya)
            try await corpus.settleIdentity(of: user, "Priya's identity verified") { $0 == .verified }
            try await corpus.peer(.priya).publishCrossSigning()
            try await corpus.settleIdentity(of: user, "Priya's verified identity changed in Fabric's store") { $0 == .verifiedThenChanged }
            corpus.manifest.expect(.verifiedIdentityChanged(user), for: .priyaDirect)
            corpus.manifest.made(.priyaIdentityReset)
        }
        let blocked = action(at: CorpusTime.wednesday(hour: 9, minute: 47)) { corpus in
            let room = try corpus.room(.priyaDirect)
            let send = SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
                content: ["msgtype": "m.text", "body": .string(Self.blockedText)], kind: .message, target: .none, thread: .main)
            _ = try await corpus.session.surface.sends.submit(send, origin: .ui)
            let echoes = corpus.session.surface.echoes
            try await corpus.scene.settle("Noor's send blocked by the trust policy", untilAsync: {
                ((try? await echoes.echoes(in: room)) ?? []).contains { if case .blocked = $0.phase { true } else { false } }
            })
            corpus.manifest.expect(.blockedSend(room), for: .priyaDirect)
            corpus.manifest.made(.trustBlockedSend)
        }
        let messages = lines.map { line in deferredMessage(line, row: .priyaDirect, room: .priyaDirect, expectation: .decrypted) }
        return [setUp, verify] + messages + [reset, blocked]
    }

    /// Settles until Fabric's store reads `user`'s identity as `accept` takes it.
    func settleIdentity(of user: UserId, _ what: String, until accept: @escaping @Sendable (UserIdentityState) -> Bool) async throws {
        let readers = session.surface.readers
        try await scene.settle(what, untilAsync: {
            (try? await readers.read { snapshot throws(StoreFailure) -> Bool in accept(try TrustGraph.userIdentity(of: user, in: snapshot)) }.value) ?? false
        })
    }
}
