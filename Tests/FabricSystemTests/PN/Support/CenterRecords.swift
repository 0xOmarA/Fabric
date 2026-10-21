import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// The root's one notification center as PN's system tests read it (PN 4.1 "Ledger and reconciler": the presenter
/// boundary is the observation point, one `RecordingPresenter` per host over one shared journal).
///
/// Every read folds the whole journal again, so a test sees what every host of the root did, in order, whichever role
/// did it. Notifications are matched to the messages that caused them by the unique text each message carries, which
/// every preview shows with the default privacy (`full`, PN 1.7.10).
struct CenterRecords: Sendable {
    /// The journal file.
    let file: URL

    /// The center as it stands now.
    func state() throws -> CenterState {
        try SharedNotificationCenter(file: file).state()
    }

    /// Every journal entry so far, oldest first.
    func journal() throws -> [CenterEntry] {
        try SharedNotificationCenter(file: file).journal()
    }

    /// Every add so far, oldest first.
    func adds() throws -> [CenterAdd] {
        try state().adds
    }

    /// The adds whose identifier names a room event (an individual notification or its placeholder) and whose text
    /// contains `text`.
    func eventAdds(containing text: String) throws -> [CenterAdd] {
        try adds().filter { add in add.kind == .event && add.text.contains(text) }
    }

    /// The distinct identifiers of the event notifications whose text contains `text`.
    func eventIdentifiers(containing text: String) throws -> Set<NotificationIdentifier> {
        Set(try eventAdds(containing: text).map(\.request.identifier))
    }

    /// The adds of `kind`, oldest first.
    func adds(of kind: PresentedKind) throws -> [CenterAdd] {
        try adds().filter { $0.kind == kind }
    }

    /// Whether a notification whose text contains `text` is delivered now.
    func isDelivered(containing text: String) throws -> Bool {
        try state().delivered.contains { $0.request.text.contains(text) }
    }

    /// The identifiers presenters removed so far, oldest first.
    func removals() throws -> [NotificationIdentifier] {
        try state().removals
    }

    /// The presenter labels that removed `identifier`, oldest first.
    func removers(of identifier: NotificationIdentifier) throws -> [String] {
        try journal().compactMap { entry in
            guard case .remove(let identifiers, let presenter) = entry, identifiers.contains(identifier) else {
                return nil
            }
            return presenter
        }
    }

    /// Whether the user dismissed `identifier`.
    func wasDismissed(_ identifier: NotificationIdentifier) throws -> Bool {
        try journal().contains { $0 == .dismiss(identifier) }
    }

    /// The adds of `identifier` journaled after the user dismissed it.
    func addsAfterDismissal(of identifier: NotificationIdentifier) throws -> Int {
        var dismissed = false
        var adds = 0
        for entry in try journal() {
            switch entry {
            case .dismiss(let dismissedIdentifier) where dismissedIdentifier == identifier: dismissed = true
            case .add(let request, _, _) where dismissed && request.identifier == identifier: adds += 1
            default: break
            }
        }
        return adds
    }

    /// The identifier of the one event notification whose text contains `text`.
    func identifier(containing text: String) throws -> NotificationIdentifier {
        guard let add = try eventAdds(containing: text).first else {
            throw HarnessFailure.malformed(what: "the center", reason: "no notification contains \(text)")
        }
        return add.request.identifier
    }

    /// Waits until each message of `texts` (the events `events`), which a response with a window over 120 s delivers,
    /// is notified: by an event notification of its own, or, when the sweep leaves `unsigned.age` out (`spec-minimum`),
    /// by its own or by its room's summary, since nothing then proves such an event younger than 120 s and it is a
    /// catch-up candidate under the limits of PN 1.7.5 (PN 1.3.4 "unknown age"). Returns the event notifications found,
    /// by text.
    @discardableResult
    func waitForEachNotified(_ texts: [String], events: [EventId], store: StoreRows, timeout: Duration = .seconds(90)) async throws
        -> [String: [CenterAdd]]
    {
        guard HarnessEnvironment.current.profileSweep.age == .omitted else {
            return try await waitForEvents(texts, timeout: timeout)
        }
        try await eventually("\(events.count) messages from \(texts.first ?? "") are notified", timeout: timeout, interval: .milliseconds(200)) {
            try store.notifiedCount(of: events) == events.count
        }
        return try eventAdds(byText: texts)
    }

    /// Waits until every text of `texts` has an event notification; returns the adds of each, by text. The journal is
    /// read once per poll, however many texts there are.
    @discardableResult
    func waitForEvents(_ texts: [String], timeout: Duration = .seconds(90)) async throws -> [String: [CenterAdd]] {
        try await eventuallyFinds("notifications for \(texts.count) messages from \(texts.first ?? "")", timeout: timeout, interval: .milliseconds(200)) {
            let found = try eventAdds(byText: texts)
            return found.count == texts.count ? found : nil
        }
    }

    /// The event notifications of each of `texts` that has any, by text, from one read of the journal.
    func eventAdds(byText texts: [String]) throws -> [String: [CenterAdd]] {
        let events = try adds().filter { $0.kind == .event }
        var found: [String: [CenterAdd]] = [:]
        for text in texts {
            let matching = events.filter { $0.text.contains(text) }
            if !matching.isEmpty {
                found[text] = matching
            }
        }
        return found
    }

    /// Waits until the center holds an add that `matches`; returns the first.
    @discardableResult
    func waitForAdd(_ what: String, timeout: Duration = .seconds(90), where matches: @escaping @Sendable (CenterAdd) -> Bool) async throws -> CenterAdd {
        try await eventuallyFinds(what, timeout: timeout, interval: .milliseconds(100)) {
            try adds().first(where: matches)
        }
    }

    /// Waits until no notification whose text contains `text` is delivered.
    func waitUntilGone(containing text: String, timeout: Duration = .seconds(90)) async throws {
        try await eventually("the notification for \(text) is removed", timeout: timeout, interval: .milliseconds(100)) {
            try !isDelivered(containing: text)
        }
    }

    /// The user removes the delivered notification `identifier`, as `RecordingPresenter.dismiss` models.
    func dismiss(_ identifier: NotificationIdentifier) throws {
        try SharedNotificationCenter(file: file).dismiss(identifier)
    }

    /// Sets the one permission of the bundle.
    func setAuthorization(_ value: PresenterAuthorization) throws {
        try SharedNotificationCenter(file: file).setAuthorization(value)
    }
}

/// What a notification identifier names, as far as the system tests tell them apart (PN 1.7.10).
enum PresentedKind: Sendable, Equatable {
    /// A room event's individual notification or placeholder (`e`).
    case event
    /// An invite (`i`).
    case invite
    /// A ring or call-waiting alert (`c`).
    case ring
    /// A missed call (`k`).
    case missedCall
    /// A room summary generation (`s`).
    case summary
    /// A verification-request alert (`v`).
    case verificationAlert
    /// A response-not-sent alert (`r`).
    case notSentAlert
    /// A quarantined-activity alert (`q`).
    case quarantineAlert
    /// A delivery-health notice (`fab1.h.`).
    case health
    /// An identifier of no known shape: a defect of the ledger, which a test reports by finding it here.
    case unknown

    /// The kind of `identifier`.
    init(_ identifier: NotificationIdentifier) {
        guard let subject = try? identifier.parts.subject else {
            self = identifier.rawValue.hasPrefix("fab1.h.") ? .health : .unknown
            return
        }
        switch subject {
        case .event: self = .event
        case .invite: self = .invite
        case .ring: self = .ring
        case .missedCall: self = .missedCall
        case .summary: self = .summary
        case .alert(.verificationRequest, _, _): self = .verificationAlert
        case .alert(.responseNotSent, _, _): self = .notSentAlert
        case .alert(.quarantinedActivity, _, _): self = .quarantineAlert
        }
    }
}

extension CenterAdd {
    /// What the add's identifier names.
    var kind: PresentedKind {
        PresentedKind(request.identifier)
    }

    /// Title, subtitle and body in one string, for matching a message's unique text.
    var text: String {
        request.text
    }

    /// Whether the add alerts the user: a sound, or an active interruption.
    var alerts: Bool {
        request.sound != .none || request.interruption == .active
    }

    /// Whether the add plays a sound.
    var sounds: Bool {
        request.sound != .none
    }

    /// The summary generation the add names, `nil` for other kinds.
    var summaryGeneration: Int64? {
        guard case .summary(_, let generation) = try? request.identifier.parts.subject else {
            return nil
        }
        return generation
    }

    /// The room nid the add names, `nil` for alerts and health notices.
    var roomNid: Int64? {
        switch try? request.identifier.parts.subject {
        case .event(let room, _), .invite(let room, _), .ring(let room, _), .missedCall(let room, _), .summary(let room, _): room.value
        case .alert, .none: nil
        }
    }
}

extension PresenterRequest {
    /// Title, subtitle and body in one string.
    var text: String {
        [content.title, content.subtitle ?? "", content.body].joined(separator: "\n")
    }
}

extension Array where Element == CenterAdd {
    /// The adds that alert the user.
    var alerting: [CenterAdd] {
        filter(\.alerts)
    }

    /// The adds that play a sound.
    var sounding: [CenterAdd] {
        filter(\.sounds)
    }

    /// The distinct identifiers among the adds.
    var identifiers: Set<NotificationIdentifier> {
        Set(map(\.request.identifier))
    }

    /// Whether the adds, oldest first, are one message's single presentation (PN 1.7.8, 1.8.3; PN-S4): one
    /// identifier, no add after the first alerts, and every later add carries text the add before it did not. A
    /// later add is then a silent update of a new revision (the sender's name resolved after the presentation, as a
    /// lazy server sends it, or an edit), which the ledger issues only where the text changed (PN 1.7.10); the same
    /// revision added again, loudly or quietly, repeats the text and is a second post.
    var presentOnceWithSilentUpdates: Bool {
        guard identifiers.count == 1 else {
            return false
        }
        let later = dropFirst()
        return later.allSatisfy { !$0.alerts } && zip(self, later).allSatisfy { earlier, update in earlier.text != update.text }
    }
}
