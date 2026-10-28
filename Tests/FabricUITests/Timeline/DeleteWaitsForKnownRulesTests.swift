import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
@testable import FabricUI
import Testing

/// Delete on an own event is DC 9.7's one exception to "an unknown answer hides nothing" (R078): a timeline row offers
/// it only once `redact(.own)` is known `allowed`, so it stays out while the shown room's rules are not read and while
/// the answer is unknown, and every other row action stays offered in both states.
struct DeleteWaitsForKnownRulesTests {
    /// The account.
    static let me = try! UserId("@me:example.org")
    /// The room's creator.
    static let alice = try! UserId("@alice:example.org")
    /// The row actions the room's rules do not decide.
    static let undecided: [TimelineRowAction] = [.reply, .react, .replyInThread, .edit, .copy, .copyLink, .viewSource, .loadMissing]

    /// With no rules read, with rules whose power inputs have not arrived, and with known power levels but an own
    /// membership not yet known, `redact(.own)` is not a known `allowed`, so Delete is left out; the actions the rules
    /// do not decide stay offered.
    @Test(arguments: RulesState.allCases)
    func deleteIsLeftOutUntilTheOwnRedactionIsKnownAllowed(_ state: RulesState) throws {
        // Arrange
        let rules = try state.rules()

        // Act
        let deleteOffered = rules.allows(.delete)
        let undecidedOffered = Self.undecided.map { rules.allows($0) }

        // Assert
        #expect(deleteOffered == (state == .knownAllowed))
        #expect(undecidedOffered == Self.undecided.map { _ in true })
        if case .read(let capabilities) = rules {
            #expect(Self.ownRedactionIsUnknown(capabilities) == (state != .knownAllowed))
        }
    }

    /// Whether the account's own redaction answer is unknown, the state the exception is about.
    static func ownRedactionIsUnknown(_ capabilities: RoomCapabilities) -> Bool {
        guard case .unknown = capabilities.redact(.own) else {
            return false
        }
        return true
    }

    /// Known version 10 power facts from the version's defaults, under which a member may redact its own events.
    static func defaultFacts() throws -> RoomPowerFacts {
        let rules = KnownRoomVersion.v10.rules
        let create = try JSONDocument.parse(Array(#"{"room_version":"10"}"#.utf8)).root
        let creators = try rules.creators(createSender: alice, content: create)
        return RoomPowerFacts(rules: rules, creators: creators, levels: rules.powerLevelsWithoutEvent())
    }
}

/// How much of the shown room's rules a row has.
enum RulesState: CaseIterable, Sendable, CustomTestStringConvertible {
    /// No timeline model gave the rules.
    case notRead
    /// The rules were read before the room's create event and power levels arrived.
    case powerUnknown
    /// The power levels are known, the account's own membership is not.
    case membershipUnknown
    /// Everything is known and the account may redact its own events.
    case knownAllowed

    /// The row's rules in this state.
    func rules() throws -> RowRoomCapabilities {
        let me = DeleteWaitsForKnownRulesTests.me
        switch self {
        case .notRead:
            return .notRead
        case .powerUnknown:
            return .read(.notRead(user: me))
        case .membershipUnknown:
            return .read(
                RoomCapabilities(
                    user: me, powerReading: .known(try DeleteWaitsForKnownRulesTests.defaultFacts()), membership: .unknown(.notYetLoaded),
                    encryption: .unencrypted))
        case .knownAllowed:
            return .read(
                RoomCapabilities(
                    user: me, powerReading: .known(try DeleteWaitsForKnownRulesTests.defaultFacts()), membership: .joined, encryption: .unencrypted))
        }
    }

    /// The state's name in test output.
    var testDescription: String {
        switch self {
        case .notRead: "rules not read"
        case .powerUnknown: "power unknown"
        case .membershipUnknown: "membership unknown"
        case .knownAllowed: "known allowed"
        }
    }
}
