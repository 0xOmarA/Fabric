package import FabricCore
package import FabricJSON
package import FabricProtocol

/// The head sections of one sync response, read before any room whatever their order in the bytes (backbone 2.2:
/// tuwunel writes `rooms` before `to_device` and `account_data`, attack R2-PERFORMANCE-10). When the device lists name
/// anyone, the joined rooms' timelines are also read for whom their membership events are about.
///
/// `next_batch` is the one section a response cannot do without: a body without a readable one is not a sync
/// response (`ResponseHeadError.missingNextBatch`), and the engine treats it as a protocol violation. Every
/// other section is optional; a section of the wrong shape is kept out of the batch, logged and counted, never
/// thrown, and an absent device-list or key-count section stays `unknown` (backbone 5.5). An unreadable
/// `device_lists` is the one whose loss would last (the next change of each user is the next word of it), so it is
/// reported to the key metadata, which has every tracked list read again (audit once-and-order-2, G1-3).
///
/// To-device events are not decoded here: the head records where each `to_device.events` array is and its length
/// (`ToDeviceEvents`), and `portions(budget:)` decodes one head unit's events at a time, so a catch-up with thousands
/// of queued room keys never holds them all while its rooms are applied (BB-A22). A bootstrap chunk, whose head is
/// discarded (D1), does not read its to-device section at all.
///
/// ```swift
/// let head = try ResponseHead.read(reader, handling: .apply(body), budget: .standard)
/// var portions = head.portions(budget: .standard)   // to-device in portions of at most 100
/// ```
package struct ResponseHead: Sendable {
    /// `next_batch`.
    package let nextBatch: SyncToken
    /// Where `to_device.events` are read from, in server order.
    let toDevice: ToDeviceEvents
    /// The key-related sections.
    package let keyMetadata: KeyMetadata
    /// Global account data, push rules first (backbone 2.2 step 4).
    package let accountData: [Decoded<AccountDataEvent>]
    /// `presence.events`: ephemeral, kept in memory only (DC 6.4 "Ephemeral").
    package let presence: [Decoded<PresenceEvent>]
    /// Sections that could not be read, by path.
    package let defects: [HeadDefect]

    /// Reads the head sections of `reader`. With `.apply(body)` each `to_device` section is indexed for reading in
    /// parts from `body` (the bytes `reader` indexed), one head segment per part (`SegmentBudget.toDevicePart`);
    /// with `.discard` it is skipped.
    package static func read(_ reader: JSONStreamReader, handling: HeadHandling, budget: SegmentBudget) throws(ResponseHeadError) -> ResponseHead {
        var collector = HeadCollector()
        for section in reader.sections {
            if section.path == ["to_device"] {
                switch handling {
                case .discard:
                    continue
                case .apply(let body):
                    let streamed: StreamedToDevice?
                    do {
                        streamed = try StreamedToDevice.of(range: section.range, in: body, partBudget: budget.toDevicePart)
                    } catch {
                        throw .unreadable(error)
                    }
                    if let streamed {
                        collector.toDevice.append(.streamed(streamed))
                        continue
                    }
                }
            }
            let view: JSONView
            do {
                view = try reader.view(of: section)
            } catch {
                throw .unreadable(error)
            }
            collector.take(SyncSectionView(.section(section, view)))
        }
        guard let nextBatch = collector.nextBatch else {
            throw .missingNextBatch
        }
        // The rooms are members of the fan-out object, never head sections: the users their timelines' membership events
        // are about are read here, one room at a time, and only when `device_lists.changed` names anyone, the one use
        // they have (`DeviceTracker.markChanged` holds back a read for such a user; the owner's report of 2026-11-17).
        if case .known(let lists) = collector.deviceLists, !lists.changed.isEmpty {
            for member in reader.members where member.group == "join" {
                let room: JSONView
                do {
                    room = try reader.view(of: member)
                } catch {
                    throw .unreadable(error)
                }
                collector.membershipEventUsers.formUnion(Self.membershipEventUsers(inTimelineOf: room))
            }
        }
        for defect in collector.defects {
            Log.sync.error(
                "a sync answer's head section could not be read and is left out (its device lists: \(defect.isDeviceLists)): \(cases: defect.error)")
        }
        return ResponseHead(
            nextBatch: nextBatch, toDevice: ToDeviceEvents(sources: collector.toDevice, count: collector.toDevice.reduce(0) { $0 + $1.count }),
            keyMetadata: KeyMetadata(
                deviceLists: collector.deviceLists, oneTimeKeyCounts: collector.oneTimeKeyCounts,
                unusedFallbackKeyTypes: collector.fallbackKeyTypes, membershipEventUsers: collector.membershipEventUsers,
                deviceListsUnreadable: collector.defects.contains(where: \.isDeviceLists)),
            accountData: Self.pushRulesFirst(collector.accountData), presence: collector.presence, defects: collector.defects)
    }

    /// The users the `m.room.member` events of `room`'s timeline are about; an event or a timeline that does not read is
    /// skipped (the room's own unit reports it).
    static func membershipEventUsers(inTimelineOf room: JSONView) -> Set<UserId> {
        guard let events = try? room.member("timeline").member("events").elements() else {
            return []
        }
        var users: Set<UserId> = []
        for event in events {
            guard (try? event.decode(String.self, at: "type")) == "m.room.member", let key = try? event.decode(String.self, at: "state_key"),
                let user = try? UserId(key)
            else {
                continue
            }
            users.insert(user)
        }
        return users
    }

    /// The head as head units, produced one at a time: to-device events in portions of at most
    /// `budget.toDeviceEvents`, the last portion carrying the key metadata and the account data. A head without
    /// to-device events is one portion.
    func portions(budget: SegmentBudget) -> HeadPortions {
        HeadPortions(toDevice: toDevice, keyMetadata: keyMetadata, accountData: accountData, budget: budget)
    }

    /// Whether the head carries anything to apply besides the position: a head of nothing shares its transaction
    /// with the first room unit.
    package var isEmpty: Bool {
        toDevice.count == 0 && accountData.isEmpty && !keyMetadata.isReported
    }

    /// `m.push_rules` first, every other type in server order, so this batch's events are evaluated against the
    /// rules the batch itself delivered (backbone 2.2 step 4).
    private static func pushRulesFirst(_ events: [Decoded<AccountDataEvent>]) -> [Decoded<AccountDataEvent>] {
        let isPushRules: (Decoded<AccountDataEvent>) -> Bool = { decoded in
            guard case .valid(let event, _) = decoded else {
                return false
            }
            return event.type.rawValue == AccountDataNames.pushRules
        }
        return events.filter(isPushRules) + events.filter { !isPushRules($0) }
    }
}

/// A head section that could not be read.
package struct HeadDefect: Sendable, Equatable {
    /// The section's path.
    package let path: [JSONKey]
    /// Why.
    package let error: JSONDecodingError

    /// Whether the section is `device_lists`.
    var isDeviceLists: Bool {
        path.first == "device_lists"
    }
}

/// Why a response's head could not be read.
package enum ResponseHeadError: Error, Sendable, Equatable {
    /// The body has no readable `next_batch`.
    case missingNextBatch
    /// A section's bytes could not be read back (the spill file changed or vanished).
    case unreadable(JSONStreamError)
}

/// Accumulates head sections as the reader yields them.
private struct HeadCollector {
    /// `next_batch`.
    var nextBatch: SyncToken?
    /// To-device sources in server order.
    var toDevice: [ToDeviceSource] = []
    /// Global account data.
    var accountData: [Decoded<AccountDataEvent>] = []
    /// Presence.
    var presence: [Decoded<PresenceEvent>] = []
    /// `device_lists`.
    var deviceLists: Knowledge<DeviceListChanges> = .unknown(.notReportedByServer)
    /// `device_one_time_keys_count`.
    var oneTimeKeyCounts: Knowledge<OneTimeKeyCounts> = .unknown(.notReportedByServer)
    /// `device_unused_fallback_key_types`.
    var fallbackKeyTypes: Knowledge<[String]> = .unknown(.notReportedByServer)
    /// Unreadable sections.
    var defects: [HeadDefect] = []
    /// The users the joined rooms' timeline membership events are about.
    var membershipEventUsers: Set<UserId> = []

    /// Takes one section.
    mutating func take(_ section: SyncSectionView) {
        switch section {
        case .nextBatch(let token): nextBatch = token
        case .accountData(let events): accountData += events
        case .presence(let events): presence += events
        case .toDevice(let events): toDevice.append(.decoded(events))
        case .deviceLists(let lists): deviceLists = .known(lists)
        case .oneTimeKeyCounts(let counts): oneTimeKeyCounts = .known(counts)
        case .unusedFallbackKeyTypes(let types): fallbackKeyTypes = .known(types)
        case .malformed(let path, _, let error): defects.append(HeadDefect(path: path, error: error))
        case .room(let room):
            if case .joined(let joined) = room.body {
                membershipEventUsers.formUnion(KeyMetadata.membershipEventUsers(of: joined.timeline.events))
            }
        case .unknown: break
        }
    }
}

/// Whether key metadata reported anything.
extension KeyMetadata {
    /// Whether any of the three sections was present.
    var isReported: Bool {
        switch (deviceLists, oneTimeKeyCounts, unusedFallbackKeyTypes) {
        case (.unknown, .unknown, .unknown): false
        default: true
        }
    }
}

/// Account-data event types DC interprets (DC 6.4 step 4).
enum AccountDataNames {
    /// `m.push_rules`.
    static let pushRules = "m.push_rules"
    /// `m.direct`.
    static let direct = "m.direct"
    /// `m.ignored_user_list`.
    static let ignoredUsers = "m.ignored_user_list"
    /// `m.fully_read`.
    static let fullyRead = "m.fully_read"
    /// `m.invite_permission_config`.
    static let invitePermission = "m.invite_permission_config"
}
