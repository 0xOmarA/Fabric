import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// An app window left open while its bundle is replaced by a newer build (U-C-7, PN 1.2.3 step 2): the old copy never
/// puts the background part back to its own build, whether the replacement happens before its pass starts or while a
/// pass is under way, and whether the new build or another copy registered meanwhile; a bundle that cannot be read
/// (a replacement half done) concludes nothing.
@Suite(.scratchDirectory)
struct ReplacedBundleRegistrationTests {
    /// A build newer than the copy under test.
    static let newerBuild = BuildStamp(bytes: Array(repeating: 8, count: 16))

    /// A copy whose bundle on disk holds a newer build touches nothing, whatever the item's status and the stamp
    /// (the new build's own, this copy's, none): no unregister, no register, the stamp unchanged, and `updating` at
    /// once, before any time passes on the manual clock (no 10 s spent looking for an agent first). Fails on a pass that
    /// does not read the bundle on disk first (deliberate mistake 1): the check before each write still keeps it from
    /// writing, but it then waits out its verification bound, which this test cancels.
    @Test(arguments: ReplacedCase.allCases)
    func aCopyWhoseBundleWasReplacedLeavesTheItemToTheNewBuild(_ replaced: ReplacedCase) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        if case .present(let stamp) = replaced.stamp {
            try await rig.preferences.writeStamp(stamp)
        }
        let launchd = rig.launchd(status: replaced.status, agent: .runs)
        let registrar = Self.registrar(rig, launchd, installed: FixedInstalledBuild(build: Self.newerBuild))

        // Act
        let reconciling = await rig.startReconcile(registrar)
        reconciling.cancel()
        let answered: RegistrationState? =
            switch await reconciling.value {
            case .success(let state): state
            case .failure: nil
            }
        let stamp = try await rig.preferences.stamp()

        // Assert
        #expect(answered == .updating)
        #expect(launchd.calls == [])
        #expect(stamp == replaced.stamp)
    }

    /// A bundle that cannot be read (its `Info.plist` missing or half written while the replacement copies) concludes
    /// nothing: for a first registration, a takeover of an older build's item and a registered item of this build, the
    /// pass makes exactly the calls, reaches exactly the state and leaves exactly the stamp of a pass over a bundle that
    /// holds this build. Fails on an unreadable bundle taken for a replaced one (deliberate mistake 2).
    @Test(arguments: HalfReplacedCase.allCases)
    func aHalfReplacedBundleConcludesNothing(_ scenario: HalfReplacedCase) async throws {
        // Arrange
        var outcomes: [String] = []

        // Act
        for installed in [AnyInstalledBuild.unreadable, .own] {
            let rig = try await RegistrationRig.make()
            try await rig.addAccount()
            if case .present(let stamp) = scenario.stamp {
                try await rig.preferences.writeStamp(stamp)
            }
            let launchd = rig.launchd(status: scenario.status, agent: .runs)
            let reading: any InstalledBuildReading =
                switch installed {
                case .unreadable: UnreadableBundle()
                case .own: FixedInstalledBuild(build: RegistrationRig.build)
                }
            let state = try await rig.reconcileThroughBothWindows(Self.registrar(rig, launchd, installed: reading))
            let stamp = try await rig.preferences.stamp()
            outcomes.append("\(state) \(launchd.calls) \(stamp)")
        }

        // Assert
        #expect(outcomes.count == 2)
        #expect(outcomes.first == outcomes.last)
        #expect(outcomes.first?.contains("updating") == false)
    }

    /// A pass already under way (looking for its item's agent, which has died) when the bundle is replaced by a newer
    /// build, or when another copy writes its stamp: at the end of its 10 s bound it neither unregisters nor registers
    /// and leaves the stamp as the other side left it, `updating`. This is the order in which the old window's pass
    /// starts first; the test above is the other order. Fails on a pass that checks the bundle and the stamp only when
    /// it starts (deliberate mistake 3), which unregisters and registers the item again under the old window.
    @Test(arguments: MidPassChange.allCases)
    func aPassUnderWayYieldsWhenTheBundleIsReplacedOrAnotherCopyRegisters(_ change: MidPassChange) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(RegistrationRig.own)
        let launchd = rig.launchd(status: .enabled, agent: .dies)
        let installed = SwitchableInstalledBuild(.build(RegistrationRig.build))
        let reconciling = await rig.startReconcile(Self.registrar(rig, launchd, installed: installed))
        let newStamp = RegistrationStamp(build: Self.newerBuild, path: RegistrationRig.path)

        // Act
        await rig.time.advance(by: RegistrationRig.bound - .milliseconds(1))
        switch change {
        case .bundleReplaced:
            installed.set(.build(Self.newerBuild))
        case .anotherCopyRegistered:
            try await rig.preferences.writeStamp(newStamp)
        }
        await rig.time.advance(by: .milliseconds(1))
        await rig.time.advance(by: RegistrationRig.registrationBound)
        let state = try await reconciling.value.get()
        let stamp = try await rig.preferences.stamp()

        // Assert
        #expect(launchd.calls == [])
        #expect(state == .updating)
        #expect(stamp == (change == .bundleReplaced ? .present(RegistrationRig.own) : .present(newStamp)))
    }

    /// The registrar of `rig` over `launchd`, reading the bundle on disk through `installed`.
    static func registrar(_ rig: RegistrationRig, _ launchd: LaunchdStandIn, installed: any InstalledBuildReading)
        -> AgentRegistrar
    {
        AgentRegistrar(
            registration: launchd, preferences: rig.preferences, accounts: rig.registry, agentStatus: rig.agentStore,
            probe: rig.probe, own: RegistrationRig.own, time: rig.time.timeSource, installed: installed)
    }
}

/// The item and the stamp a replaced copy finds.
enum ReplacedCase: CaseIterable, Sendable, CustomTestStringConvertible {
    /// The new build already registered its own item and stamp.
    case newBuildRegistered
    /// The item and stamp are still this copy's.
    case stillThisCopys
    /// No item and no stamp.
    case nothingRegistered

    /// The item's status.
    var status: AgentRegistrationStatus {
        switch self {
        case .newBuildRegistered, .stillThisCopys: .enabled
        case .nothingRegistered: .notRegistered
        }
    }

    /// The stamp.
    var stamp: StampReading {
        switch self {
        case .newBuildRegistered:
            .present(RegistrationStamp(build: ReplacedBundleRegistrationTests.newerBuild, path: RegistrationRig.path))
        case .stillThisCopys: .present(RegistrationRig.own)
        case .nothingRegistered: .absent
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .newBuildRegistered: "the new build registered"
        case .stillThisCopys: "still this copy's"
        case .nothingRegistered: "nothing registered"
        }
    }
}

/// The passes a half-replaced bundle must not change.
enum HalfReplacedCase: CaseIterable, Sendable, CustomTestStringConvertible {
    /// No item, no stamp: a first registration.
    case firstRegistration
    /// An older build's item at this path: step 4's takeover.
    case olderBuildsItem
    /// This copy's item with its agent running.
    case thisCopysItem

    /// The item's status.
    var status: AgentRegistrationStatus {
        switch self {
        case .firstRegistration: .notRegistered
        case .olderBuildsItem, .thisCopysItem: .enabled
        }
    }

    /// The stamp.
    var stamp: StampReading {
        switch self {
        case .firstRegistration: .absent
        case .olderBuildsItem: .present(RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.path))
        case .thisCopysItem: .present(RegistrationRig.own)
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .firstRegistration: "first registration"
        case .olderBuildsItem: "an older build's item"
        case .thisCopysItem: "this copy's item"
        }
    }
}

/// What changes while a pass is under way.
enum MidPassChange: CaseIterable, Sendable, CustomTestStringConvertible {
    /// The bundle on disk becomes a newer build.
    case bundleReplaced
    /// Another copy (the new build, opened beside the old window) writes its stamp.
    case anotherCopyRegistered

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .bundleReplaced: "bundle replaced"
        case .anotherCopyRegistered: "another copy registered"
        }
    }
}

/// Which bundle a comparison run reads.
enum AnyInstalledBuild: Sendable {
    /// One that cannot be read.
    case unreadable
    /// One that holds this build.
    case own
}

/// A bundle on disk that holds `build`.
struct FixedInstalledBuild: InstalledBuildReading {
    /// The build on disk.
    let build: BuildStamp

    /// The build.
    func installed() -> InstalledBuild {
        .build(build)
    }
}

/// A bundle whose `Info.plist` cannot be read (a replacement half done).
struct UnreadableBundle: InstalledBuildReading {
    /// Unreadable.
    func installed() -> InstalledBuild {
        .unreadable
    }
}

/// A bundle on disk a test replaces while a pass runs.
final class SwitchableInstalledBuild: InstalledBuildReading {
    /// What the disk holds now.
    private let current: Mutex<InstalledBuild>

    /// A bundle holding `installed`.
    init(_ installed: InstalledBuild) {
        current = Mutex(installed)
    }

    /// Replaces what the disk holds.
    func set(_ installed: InstalledBuild) {
        current.withLock { $0 = installed }
    }

    /// What the disk holds now.
    func installed() -> InstalledBuild {
        current.withLock { $0 }
    }
}
