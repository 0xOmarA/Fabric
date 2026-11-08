import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Foundation
import Testing

/// `PushEvaluator` against the decisions tuwunel, whose push rules are ruma's evaluator, recorded for the same events
/// (PN 4.1): `Tests/Fixtures/push/tuwunel-twins.json` holds, for each of 37 events in five unencrypted rooms of
/// tuwunel 1.9.3, the event as tuwunel served it, the room's `m.room.create` and `m.room.power_levels` and its joined
/// member count, the observer's rules as tuwunel served them (`GET /pushrules/`, tuwunel's extra defaults included),
/// and the actions tuwunel listed for the observer in `GET /notifications` (an event it did not list is silent).
///
/// The recording is the server's fact, so nothing here starts a server or waits for one: the differential check runs
/// on the recorded inputs. When the pinned tuwunel changes the file is recorded again with `PushTwinScenario` (the
/// tuwunel side) and the rules and events of the live test this one replaced (`EvaluatorTuwunelTests` at e15803ce:
/// four users, thirteen rules exercising every spec condition kind, five rooms and the 37 events), reading `GET
/// /notifications` once tuwunel has listed the last event.
struct PushEvaluatorGoldenTests {
    /// For every recorded event Fabric's decision equals tuwunel's: whether it notifies, whether it highlights and its
    /// sound. The events reach every spec condition kind (content keywords with word-bounded globs, `event_match` on a
    /// topic, `event_property_is` and `event_property_contains`, `room_member_count`, `sender_notification_permission`,
    /// `contains_display_name`, a muted room, a sender rule, a room rule, an underride, a disabled rule, an unknown
    /// condition kind) and every default rule (notices, user and room mentions from a moderator, a member, a version 12
    /// creator and under `notifications.room` 0, edits, reactions, server ACLs, member events, an invite for the
    /// observer, tombstones, calls, encrypted-typed events in a group and a two-member room, tuwunel's poll rules), and the
    /// recording holds both kinds of decision: at least 18 that notify, 10 silent and one that highlights.
    @Test func evaluatorMatchesTuwunelsRecordedDecisionsOnTwinRooms() throws {
        // Arrange
        let golden = try PushTwinGolden.load()

        // Act
        var comparisons: [TwinComparison] = []
        for subject in golden.subjects {
            let decision = PushEvaluator().evaluate(
                try PushableEvent(clear: subject.event, room: subject.room), rules: golden.rules, context: try golden.context(of: subject))
            comparisons.append(TwinComparison(label: subject.label, fabric: TwinEffect(decision), tuwunel: subject.tuwunel))
        }

        // Assert
        #expect(comparisons.count == 37)
        #expect(comparisons.filter { $0.tuwunel.notifies }.count >= 18)
        #expect(comparisons.filter { !$0.tuwunel.notifies }.count >= 10)
        #expect(comparisons.contains { $0.tuwunel.highlights })
        for comparison in comparisons {
            #expect(comparison.fabric == comparison.tuwunel, "\(comparison.label): Fabric \(String(describing: comparison.fabric)), tuwunel \(comparison.tuwunel)")
        }
    }
}

/// The recorded twin rooms.
struct PushTwinGolden {
    /// The observer, whose rules and notifications were recorded.
    let observer: UserId
    /// The observer's global display name, which tuwunel reads for `contains_display_name`.
    let displayName: String
    /// The observer's rules as tuwunel served them.
    let rules: PushRuleset
    /// The events in the order they were sent.
    let subjects: [PushTwinSubject]
    /// The document the subjects' views point into.
    let document: JSONDocument

    /// The checked-in recording.
    static func load() throws -> PushTwinGolden {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bytes = [UInt8](try Data(contentsOf: root.appending(path: "Fixtures/push/tuwunel-twins.json")))
        let document = try JSONDocument.parse(bytes)
        let json = document.root
        let observer = try json.decode(UserId.self, at: "observer")
        let rules = PushRuleset(try json.member("pushRules").decode(PushRulesetDefinition.self, at: "global"), ownUserId: observer)
        let subjects = try json.member("subjects").elements().map(PushTwinSubject.init(json:))
        return PushTwinGolden(
            observer: observer, displayName: try json.decode(String.self, at: "observerDisplayName"), rules: rules, subjects: subjects,
            document: document)
    }

    /// The context tuwunel had for `subject`: the observer's display name, the room's joined member count, and the
    /// sender's power and the notification levels under the room's version rules, from its recorded state.
    func context(of subject: PushTwinSubject) throws -> PushEvaluationContext {
        let createContent = try subject.create.member("content")
        guard let version = KnownRoomVersion(rawValue: (try createContent.decodeIfPresent(String.self, at: "room_version")) ?? "1") else {
            throw PushGoldenFailure.unknownRoomVersion(subject.label)
        }
        let rules = version.rules
        let creators = try rules.creators(createSender: try subject.create.decode(UserId.self, at: "sender"), content: createContent)
        let levels = try subject.powerLevels.map { try rules.powerLevels(from: try $0.member("content"), creators: creators) } ?? rules.powerLevelsWithoutEvent()
        return PushEvaluationContext(
            ownUserId: observer, ownDisplayName: .known(UserText(displayName)), joinedMemberCount: .known(subject.joinedMembers),
            senderPower: .known(levels.effectivePower(of: subject.sender, creators: creators)), notificationPowers: .known(NotificationPowers(levels)))
    }
}

/// One recorded event.
struct PushTwinSubject {
    /// What the event exercises.
    let label: String
    /// Its room.
    let room: RoomId
    /// Its sender.
    let sender: UserId
    /// The event as tuwunel served it.
    let event: JSONView
    /// The room's joined member count.
    let joinedMembers: Int
    /// The room's `m.room.create` event.
    let create: JSONView
    /// The room's `m.room.power_levels` event, absent when the room has none.
    let powerLevels: JSONView?
    /// The effect tuwunel recorded.
    let tuwunel: TwinEffect

    /// A subject of the recording.
    init(json: JSONView) throws {
        label = try json.decode(String.self, at: "label")
        room = try json.decode(RoomId.self, at: "room")
        sender = try json.decode(UserId.self, at: "sender")
        event = try json.member("event")
        joinedMembers = try json.decode(Int.self, at: "joinedMembers")
        create = try json.member("create")
        let levels = try json.member("powerLevels")
        powerLevels = (try? levels.value()) == .null ? nil : levels
        let effect = try json.member("tuwunel")
        tuwunel = TwinEffect(
            notifies: try effect.decode(Bool.self, at: "notifies"), highlights: try effect.decode(Bool.self, at: "highlights"),
            sound: try effect.decodeIfPresent(String.self, at: "sound"))
    }
}

/// Fabric's and tuwunel's effect for one event.
struct TwinComparison {
    /// What the event exercises.
    let label: String
    /// Fabric's effect (`nil` when undetermined, which a complete context never gives).
    let fabric: TwinEffect?
    /// tuwunel's effect.
    let tuwunel: TwinEffect
}

/// The effect of a decision that tuwunel's notification list can show: notify or not, highlight and sound.
struct TwinEffect: Sendable, Equatable, CustomStringConvertible {
    /// Whether the event notifies.
    let notifies: Bool
    /// Whether it highlights (only meaningful when it notifies).
    let highlights: Bool
    /// The sound tweak's name, if any.
    let sound: String?

    /// The silent effect.
    static let silent = TwinEffect(notifies: false, highlights: false, sound: nil)

    /// The effect of Fabric's decision; an undetermined decision is not an effect tuwunel can show.
    init?(_ decision: PushDecision) {
        switch decision {
        case .notify(let presentation):
            self.init(notifies: true, highlights: presentation.highlight == .highlight, sound: Self.name(of: presentation.sound))
        case .silent:
            self = .silent
        case .undetermined:
            return nil
        }
    }

    /// An effect of the given parts.
    init(notifies: Bool, highlights: Bool, sound: String?) {
        self.notifies = notifies
        self.highlights = highlights
        self.sound = sound
    }

    /// The tweak's sound name.
    private static func name(of sound: SoundTweak) -> String? {
        switch sound {
        case .none: nil
        case .standard: "default"
        case .ring: "ring"
        case .named(let name): name
        }
    }

    /// `notify highlight= sound=` or `silent`.
    var description: String {
        notifies ? "notify highlight=\(highlights) sound=\(sound ?? "-")" : "silent"
    }
}

/// Why the recording could not be read.
enum PushGoldenFailure: Error {
    /// A subject's room has a version Fabric does not know.
    case unknownRoomVersion(String)
}
