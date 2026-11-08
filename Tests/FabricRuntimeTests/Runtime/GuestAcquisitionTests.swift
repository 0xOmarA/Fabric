import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// A guest's owner at acquisition (ES 1.2.5, 1.2.7, 1.4.7; EI 1.36, S13; PN 1.3.7): it records the versions its server
/// advertises, the guest's capabilities and media endpoints follow what it recorded, and every request the acquisition
/// and the bootstrap jobs send is on `guest_access.md`'s list for that version or needs no token. Each launch is a
/// production `ProcessRuntime` against a `ServerModel` (`GuestWorld`); the runtime settles before anything is read, and
/// no clock moves.
@Suite(.serialized, .scratchDirectory)
struct GuestAcquisitionTests {
    /// The versions each acquisition reads, in launch order: legacy media below v1.12, then the versions that add the
    /// guest's removal of its display name (v1.16) and its redaction (v1.18).
    static let steps: [[String]] = [
        ["v1.1", "v1.2", "v1.11"], ["v1.1", "v1.2", "v1.12"], ["v1.1", "v1.2", "v1.15"], ["v1.1", "v1.2", "v1.17"], ["v1.1", "v1.2", "v1.19"],
    ]

    /// Five acquisitions of one guest, the server advertising v1.11, v1.12, v1.15, v1.17 and v1.19 in turn: each records
    /// exactly what `/versions` answered then (one `/versions` per acquisition); the guest's media reads are legacy on
    /// v1.11 and authenticated from v1.12; removing the display name is offered from v1.17 and needs a full account
    /// before; redaction is offered on v1.19 only; setting the display name and reacting are offered throughout, sending
    /// an attachment never. Every request of the guest's device is listed for the version advertised at its launch.
    @Test func acquisitionRecordsTheAdvertisedVersionsAndCapabilitiesFollowThem() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: Self.steps[0])

        // Act
        var readings: [GuestFactsReading] = []
        var unlisted: [String] = []
        for versions in Self.steps {
            world.advertise(versions)
            let start = world.server.exchanges.count
            let launch = try await world.launch()
            readings.append(try await launch.recordedFacts())
            await launch.quit()
            unlisted += try GuestRequestJudge.unlisted(world.guestRequests(from: start), advertising: try Self.newest(of: versions))
        }
        let versionReads = world.server.count(matching: GuestWorld.versions)
        world.server.shutDown()

        // Assert
        #expect(readings.map(\.versions) == Self.steps.map { .known(SupportedVersions(versions: $0)) })
        #expect(versionReads == Self.steps.count)
        #expect(readings.map(\.generation) == [.legacy, .authenticated, .authenticated, .authenticated, .authenticated])
        #expect(
            readings.map { $0.capabilities.availability(of: .removeDisplayName) } == [
                .needsFullAccount, .needsFullAccount, .needsFullAccount, .offered, .offered,
            ])
        #expect(
            readings.map { $0.capabilities.availability(of: .redact) } == [
                .needsFullAccount, .needsFullAccount, .needsFullAccount, .needsFullAccount, .offered,
            ])
        #expect(readings.allSatisfy { $0.capabilities.availability(of: .setDisplayName) == .offered })
        #expect(readings.allSatisfy { $0.capabilities.availability(of: .react) == .offered })
        #expect(readings.allSatisfy { $0.capabilities.availability(of: .sendAttachment) == .needsFullAccount })
        #expect(unlisted == [])
    }

    /// In the app and in the agent, a guest's acquisition and its bootstrap jobs (the device's keys, the first `/sync`)
    /// send only operations `guest_access.md` lists on a server advertising v1.19, or that need no token: no backup
    /// version read, no cross-signing or signature upload, no rollback marker, no push rules. The device's keys went up
    /// and the first `/sync` was sent, so the run covered both.
    @Test(arguments: [RuntimeRole.app, .agent])
    func guestAcquisitionSendsOnlyGuestListedOperations(_ role: RuntimeRole) async throws {
        // Arrange
        let world = try await GuestWorld.make(role: role, versions: ["v1.1", "v1.2", "v1.19"])

        // Act
        let launch = try await world.launch()
        let requests = world.guestRequests()
        await launch.quit()
        world.server.shutDown()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(unlisted == [])
        #expect(requests.contains { $0.method == .post && $0.path == "/_matrix/client/v3/keys/upload" })
        #expect(requests.contains { $0.method == .get && $0.path == "/_matrix/client/v3/sync" })
    }

    /// The newest `v1.x` version of `versions`.
    static func newest(of versions: [String]) throws(GuestAcquisitionTestError) -> SpecVersion {
        guard let newest = versions.compactMap(SpecVersion.init).max() else {
            throw .noVersion
        }
        return newest
    }
}

/// Why a step of the acquisition tests could not be set up.
enum GuestAcquisitionTestError: Error {
    /// A step advertises no `v1.x` version.
    case noVersion
}
