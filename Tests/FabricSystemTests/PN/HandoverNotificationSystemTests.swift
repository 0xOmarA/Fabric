import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// Notifications and decryption across owner changes at every point of the incoming pipeline (PN 1.3, 1.7.5, 1.8.3;
/// PN-S3, C3; BB 3.4, 3.5, BB-A6), on a `HostPair`: the owner is parked at one crash point of a sync batch, its Olm
/// to-device step, the ledger's commit or a reconciler pass while it applies a batch of Bob's (a new room key over Olm,
/// an encrypted and a plain message), and the account is handed over there by a yield, a quit or a death; and the owner
/// dies in the last pass of its yield or its quit, between that pass's first add and its record. Every interleaving the
/// old storm hoped to reach in five minutes is one case here, and the coverage tests fail when a delivery or a handover
/// reaches a point that has none.
@Suite(.scratchDirectory)
struct HandoverNotificationSystemTests {
    /// PN-S3 and C3: wherever in the incoming pipeline the owner is cut, and however the account changes hands there,
    /// nothing is lost or doubled. Bob's message before the cut, the one being applied at it and the one after it are
    /// each placed once and every encrypted one decrypted (no message is left undecryptable: each new room key reached
    /// the owner of its batch over the stored Olm session); each has exactly one notification identifier with one
    /// alerting add at most (a later add is a silent replacement); Alice's device claimed no one-time key (no Olm
    /// session was built again) and never had two `/sync`s in flight.
    @Test(arguments: DeliveryPoint.allCases, HandoverKind.allCases)
    func handoverAtEveryPipelinePointLosesAndDuplicatesNothing(point: DeliveryPoint, kind: HandoverKind) async throws {
        try await HostPair.with(named: "pipeline-\(point.rawValue)-\(kind.rawValue)") { pair in
            // Arrange
            let owner = try await pair.owner(for: kind)
            let before = try await pair.deliver("before")
            try await pair.settle()

            // Act
            let cut = try await pair.cut(owner, at: point.rawValue, by: kind) {
                let delivery = try await pair.deliver("cut")
                if point.isInAPresentationPass {
                    try await pair.present(on: owner.host)
                }
                return delivery
            }
            let after = try await pair.deliver("after")
            try await pair.settle()
            let deliveries = [before, cut.made, after]
            let successor = cut.successor.host
            let states = try await successor.eventStates(deliveries.flatMap(\.events), account: pair.alice.key)
            let adds = try deliveries.flatMap(\.texts).map { try pair.adds(containing: $0, through: successor) }

            // Assert
            #expect(cut.boundary.point.name == point.rawValue)
            #expect(cut.successor.generation == owner.generation + 1)
            #expect(states.map(\.placements) == Array(repeating: 1, count: 6))
            #expect(states.map(\.body) == deliveries.flatMap(\.decryptedBodies))
            #expect(adds.map { Set($0.map(\.request.identifier)).count } == Array(repeating: 1, count: 6))
            #expect(adds.allSatisfy { $0.alerting.count <= 1 })
            #expect(pair.claims == 0)
            #expect(pair.peakSyncsInFlight == 1)
        }
    }

    /// PN-S3, C3 and PN 1.8.4: the owner dies in its last reconciler pass, after the pass added the first notification
    /// of a batch it applied and before it recorded that add (the agent while it yields to a launched app, the app
    /// after `SIGTERM`). The member standing by finds the add in the delivered list and records it without a second
    /// add: each of Bob's messages before, in and after the cut batch is placed once and decrypted and was added to the
    /// center exactly once (not even a quiet second add), under one notification identifier and alerting at most once;
    /// no one-time key was claimed and never two `/sync`s were in flight.
    @Test(arguments: LastPassHandover.allCases)
    func ownerDyingInItsLastPassLeavesOneNotificationPerMessage(handover: LastPassHandover) async throws {
        try await HostPair.with(named: "last-pass-\(handover.rawValue)") { pair in
            // Arrange
            let owner = try await pair.owner(for: handover.ownerKind)
            let before = try await pair.deliver("before")
            try await pair.settle()

            // Act
            let cut = try await pair.dieInTheLastPass(owner, by: handover) { try await pair.deliver("cut") }
            let after = try await pair.deliver("after")
            try await pair.settle()
            let deliveries = [before, cut.made, after]
            let successor = cut.successor.host
            let states = try await successor.eventStates(deliveries.flatMap(\.events), account: pair.alice.key)
            let adds = try deliveries.flatMap(\.texts).map { try pair.adds(containing: $0, through: successor) }

            // Assert
            #expect(cut.boundary.point.name == LastPassHandover.point)
            #expect(cut.successor.generation == owner.generation + 1)
            #expect(states.map(\.placements) == Array(repeating: 1, count: 6))
            #expect(states.map(\.body) == deliveries.flatMap(\.decryptedBodies))
            #expect(adds.map(\.count) == Array(repeating: 1, count: 6))
            #expect(adds.map { Set($0.map(\.request.identifier)).count } == Array(repeating: 1, count: 6))
            #expect(adds.allSatisfy { $0.alerting.count <= 1 })
            #expect(pair.claims == 0)
            #expect(pair.peakSyncsInFlight == 1)
        }
    }

    /// The cases above name every crash point a handover reaches: the owner's crash world, recorded from the start of a
    /// yield or a quit with one of Bob's batches applied and not yet presented until the successor owns, reaches the
    /// points of `DeliveryPoint` (its last pass presents the batch) and `notify.midLastPass`, besides the store and
    /// shared-file commits every write passes, so a point added to a handover fails here until it has its cases.
    @Test(arguments: LastPassHandover.allCases)
    func everyPointAHandoverReachesHasHandoverCases(handover: LastPassHandover) async throws {
        try await HostPair.with(named: "handover-points-\(handover.rawValue)") { pair in
            // Arrange
            let owner = try await pair.owner(for: handover.ownerKind)
            _ = try await pair.deliver("recorded")
            try await pair.rig.time.settle()
            let reachedBefore = owner.host.scope.boundaries.count

            // Act
            _ = try await pair.handOver(owner, by: handover)
            let reached = owner.host.scope.boundaries.dropFirst(reachedBefore).map(\.point.name)
            let own = Set(reached.filter(PipelinePoints.isPipelinePoint)).subtracting(DeliveryPoint.allCases.map(\.rawValue))

            // Assert
            #expect(own == [LastPassHandover.point])
        }
    }

    /// The cases above name every crash point a delivery reaches: the owner's crash world, recorded while it applies
    /// one of Bob's batches and presents its notifications, reaches exactly the points of `DeliveryPoint` besides the
    /// store and shared-file commits every write passes, so a point added to the pipeline fails here until it has its
    /// cases.
    @Test func everyPointADeliveryReachesHasHandoverCases() async throws {
        try await HostPair.with(named: "pipeline-points") { pair in
            // Arrange
            let reachedBefore = pair.agent.scope.boundaries.count

            // Act
            _ = try await pair.deliver("recorded")
            try await pair.settle()
            let reached = pair.agent.scope.boundaries.dropFirst(reachedBefore).map(\.point.name)

            // Assert
            #expect(Set(reached.filter(PipelinePoints.isPipelinePoint)) == Set(DeliveryPoint.allCases.map(\.rawValue)))
        }
    }
}

/// The crash points of a delivery, in the order the owner reaches them (DC 20.3, PN 1.8.3, EI 1.4).
enum DeliveryPoint: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The batch is parsed; nothing of it is stored.
    case afterParse = "sync.afterParse"
    /// The batch's to-device events are decrypted with the stored Olm session, before the batch commits.
    case afterToDevice = "e2ee.afterToDevice"
    /// The batch, its ledger candidates and its room keys are about to commit.
    case beforeCommit = "sync.beforeCommit"
    /// A segment of the batch committed.
    case afterSegment = "sync.afterSegment"
    /// The batch committed; its position is not published to readers yet.
    case afterCommitBeforePublish = "sync.afterCommitBeforePublish"
    /// A reconciler pass removed what it withdrew and has not ended.
    case afterRemoveBeforePassEnd = "notify.afterRemoveBeforePassEnd"
    /// The pass decided to present a notification and has not added it.
    case afterDecisionBeforeAdd = "notify.afterDecisionBeforeAdd"
    /// The notification center holds the add.
    case centerAfterAdd = "center.afterAdd"
    /// The add is in the center and not yet recorded in the ledger.
    case afterAddBeforeRecord = "notify.afterAddBeforeRecord"

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Whether the owner reaches the point in a reconciler pass, which its coalescing delay starts only once its clock
    /// moves, rather than in the batch the delivery's `/sync` answer brings.
    var isInAPresentationPass: Bool {
        switch self {
        case .afterParse, .afterToDevice, .beforeCommit, .afterSegment, .afterCommitBeforePublish: false
        case .afterRemoveBeforePassEnd, .afterDecisionBeforeAdd, .centerAfterAdd, .afterAddBeforeRecord: true
        }
    }
}

/// Which crash points the handover cases enumerate.
enum PipelinePoints {
    /// Whether a point named `name` is a pipeline step of its own, rather than a store or shared-file commit that every
    /// write passes (whose cuts are the steps' own) or the lease's bump (a handover's, never a pipeline's).
    static func isPipelinePoint(_ name: String) -> Bool {
        !name.hasPrefix("store.") && !name.hasPrefix("shared.") && name != "lease.afterBump"
    }
}
