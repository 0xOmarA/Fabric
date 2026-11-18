import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestServer
import FabricUI

/// SAS verification of a person through the window's verification sheet (DESIGN.md 5.2 rows 2 and 16, G-PEER-SAS): the
/// person's peer requests verification of Noor's device by to-device message and runs SAS with the v2 MAC over its device
/// and master keys; the window's sheet accepts and confirms that the codes match, as the user presses its buttons, and
/// Fabric signs the person's master key with Noor's user-signing key. Every message travels through the world: the peer's
/// by its own `/sync` and sends, Fabric's through its sync and send paths.
extension DesignCorpus {
    /// Verifies `person` by SAS through the window's sheet, then closes the sheet as its close button does, and settles
    /// until Fabric's store reads the person's identity as verified by this account. Fails when the sheet and the peer
    /// show different codes, or when either side ends the flow anything but verified.
    func verifyBySas(_ person: CorpusPerson) async throws {
        let peer = try await peer(person)
        let world = try world(of: person)
        guard let controller = scene.composition.window else {
            throw CorpusFailure.fabric("no main window")
        }
        let verifications = session.verifications
        let id = try await peer.requestVerification(of: try user(.noor), device: session.surface.account.deviceId, at: world.server.now)
        try await scene.settle("\(person.displayName)'s request in the window's verification sheet") {
            controller.verificationSheet.model?.state.step == .incomingRequest
        }
        guard let sheet = controller.verificationSheet.model else {
            throw CorpusFailure.fabric("no verification sheet")
        }
        await scene.operate("scene.acceptVerification") { sheet.perform(.accept) }
        try await scene.settle("the sheet waiting for \(person.displayName) to start") { sheet.state.step != .incomingRequest && sheet.state.pending == nil }
        await scene.rest()
        try await peer.sync()
        guard case .ready = await peer.verification(id)?.phase else {
            throw CorpusFailure.fabric("\(person.displayName)'s device has no ready from the sheet: \(String(describing: await peer.verification(id)?.phase))")
        }
        try await peer.startSas(id)
        await scene.rest()
        try await peer.sync()
        await scene.rest()
        try await peer.sync()
        try await scene.settle("the sheet comparing \(person.displayName)'s codes") {
            if case .comparing = sheet.state.step { true } else { false }
        }
        guard case .comparing(let shown) = sheet.state.step, case .comparing(let theirs) = await peer.verification(id)?.phase,
            let decimals = theirs.decimals, shown.numbers == [decimals.first, decimals.second, decimals.third]
        else {
            throw CorpusFailure.fabric("the sheet and \(person.displayName)'s device do not compare the same codes")
        }
        await scene.operate("scene.confirmVerification") { sheet.perform(.confirmSas) }
        await scene.rest()
        try await peer.sync()
        try await peer.confirmSas(id)
        await scene.rest()
        try await peer.sync()
        await scene.rest()
        try await settleIdentity(of: try user(person), "\(person.displayName)'s identity verified in Fabric's store") { $0 == .verified }
        guard case .verified = await peer.verification(id)?.phase else {
            throw CorpusFailure.fabric("\(person.displayName)'s device did not end the flow verified: \(String(describing: await peer.verification(id)?.phase))")
        }
        await scene.operate("scene.closeVerification") {
            verifications.closed(sheet)
            verifications.dismiss(sheet)
        }
    }
}
