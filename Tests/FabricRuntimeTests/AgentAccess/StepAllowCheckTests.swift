import FabricCore
import FabricRuntime
import FabricStore
import FabricWork
import Synchronization
import Testing

/// `StepAllowCheck` (agent access 4.6, 4.7): a step allowed after its client's access changed submits nothing. The
/// check passes only for an `allowed` step whose client still holds a current, anchored grant that admits the payload's
/// class, with its room still visible.
struct StepAllowCheckTests {
    /// The client.
    private static let client = ClientKey(sha256Digest: Array(repeating: 7, count: 32))
    /// Alice's account.
    private static let account = try! AccountKey("11111111111111111111111111111111")
    /// The room.
    private static let room = try! RoomId("!design:example.org")
    /// A `converse` step in the room.
    private static let step = AllowCheckedStep(client: client, account: account, actionClass: .converse, room: room)

    /// A grant under Read and Send consenting to `classes`.
    private static func granted(_ classes: Set<ActionClass>, scope: AccessScope = .readAndSend) -> StepGrantLookup {
        .granted(StepGrantView(scope: scope, consentedClasses: classes, generation: 3))
    }

    /// An allowed step under a current grant that admits its class, in a visible room, is submitted.
    @Test func allowedStepUnderAnAdmittingGrantIsSubmitted() async {
        // Arrange
        let grants = FixedStepGrants(lookup: Self.granted([.read, .converse]), hidden: [])

        // Act
        let verdict = await StepAllowCheck.verdict(for: Self.step, state: .allowed, grants: grants)

        // Assert
        #expect(verdict == .submit)
    }

    /// After revocation, an unverified anchor, access turned off, or a narrowing to Read Only or without the class, the
    /// step is withdrawn with the reason.
    @Test func changedAccessWithdrawsTheStep() async {
        // Arrange
        let lookups: [StepGrantLookup] = [.notGranted, .anchorUnverified, .accessOff, Self.granted([.read, .converse], scope: .read), Self.granted([.read])]

        // Act
        var verdicts: [StepAllowVerdict] = []
        for lookup in lookups {
            verdicts.append(await StepAllowCheck.verdict(for: Self.step, state: .allowed, grants: FixedStepGrants(lookup: lookup, hidden: [])))
        }

        // Assert
        #expect(verdicts == [.withdraw(.accessRevoked), .withdraw(.grantsUnverified), .withdraw(.accessOff), .withdraw(.narrowed), .withdraw(.narrowed)])
    }

    /// A step whose room the grant now hides is withdrawn.
    @Test func hiddenRoomWithdrawsTheStep() async {
        // Arrange
        let grants = FixedStepGrants(lookup: Self.granted([.read, .converse]), hidden: [Self.room])

        // Act
        let verdict = await StepAllowCheck.verdict(for: Self.step, state: .allowed, grants: grants)

        // Assert
        #expect(verdict == .withdraw(.roomHidden))
    }

    /// A step that is not `allowed` (withdrawn by the cancel route, refused, done or expired) is never submitted, and
    /// the grant is not even read.
    @Test(arguments: [StepState.pending, .refused, .withdrawn, .done, .expired])
    func stepThatIsNotAllowedSubmitsNothing(state: StepState) async {
        // Arrange
        let grants = FixedStepGrants(lookup: Self.granted([.read, .converse]), hidden: [])

        // Act
        let verdict = await StepAllowCheck.verdict(for: Self.step, state: state, grants: grants)

        // Assert
        #expect(verdict == .withdraw(.notAllowed(state)))
        #expect(grants.reads == 0)
    }

    /// A step-class payload is admitted with its step under Read and Send when its class was consented to.
    @Test func stepClassPayloadPassesWithItsConsent() async {
        // Arrange
        let moderation = AllowCheckedStep(client: Self.client, account: Self.account, actionClass: .moderation, room: nil)

        // Act
        let consented = await StepAllowCheck.verdict(
            for: moderation, state: .allowed, grants: FixedStepGrants(lookup: Self.granted([.read, .moderation]), hidden: []))
        let unconsented = await StepAllowCheck.verdict(
            for: moderation, state: .allowed, grants: FixedStepGrants(lookup: Self.granted([.read, .converse]), hidden: []))

        // Assert
        #expect(consented == .submit)
        #expect(unconsented == .withdraw(.narrowed))
    }
}

/// Grants fixed by the test, counting reads.
private final class FixedStepGrants: StepGrantReading {
    /// The lookup every client and account gets.
    private let lookup: StepGrantLookup
    /// The hidden rooms.
    private let hidden: Set<RoomId>
    /// How many grant reads were made.
    private let count = Mutex(0)

    /// Grants answering `lookup`, with `hidden` hidden.
    init(lookup: StepGrantLookup, hidden: Set<RoomId>) {
        self.lookup = lookup
        self.hidden = hidden
    }

    /// The fixed lookup.
    func grant(of client: ClientKey, on account: AccountKey) async -> StepGrantLookup {
        count.withLock { $0 += 1 }
        return lookup
    }

    /// Whether the room is visible.
    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        !hidden.contains(room)
    }

    /// How many grant reads were made.
    var reads: Int {
        count.withLock { $0 }
    }
}
