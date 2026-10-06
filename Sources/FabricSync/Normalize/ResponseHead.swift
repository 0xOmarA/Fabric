package import FabricCore
package import FabricJSON
package import FabricProtocol

/// The head sections of one sync response, read before any room whatever their order in the bytes (backbone 2.2:
/// tuwunel writes `rooms` before `to_device` and `account_data`, attack R2-PERFORMANCE-10).
///
/// `next_batch` is the one section a response cannot do without: a body without a readable one is not a sync
/// response (`ResponseHeadError.missingNextBatch`), and the engine treats it as a protocol violation. Every
/// other section is optional; a section of the wrong shape is kept out of the batch and counted, never thrown,
/// and an absent device-list or key-count section stays `unknown` (backbone 5.5).
///
/// ```swift
/// let head = try ResponseHead.read(reader)
/// let segments = head.segments(budget: .standard)   // to-device in portions of at most 500
/// ```
package struct ResponseHead: Sendable {
    /// `next_batch`.
    package let nextBatch: SyncToken
    /// `to_device.events`, in server order.
    package let toDevice: [Decoded<ToDeviceEvent>]
    /// The key-related sections.
    package let keyMetadata: KeyMetadata
    /// Global account data, push rules first (backbone 2.2 step 4).
    package let accountData: [Decoded<AccountDataEvent>]
    /// `presence.events`: ephemeral, kept in memory only (DC 6.4 "Ephemeral").
    package let presence: [Decoded<PresenceEvent>]
    /// Sections that could not be read, by path.
    package let defects: [HeadDefect]

    /// Reads the head sections of `reader`.
    package static func read(_ reader: JSONStreamReader) throws(ResponseHeadError) -> ResponseHead {
        var collector = HeadCollector()
        for section in reader.sections {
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
        return ResponseHead(
            nextBatch: nextBatch, toDevice: collector.toDevice,
            keyMetadata: KeyMetadata(
                deviceLists: collector.deviceLists, oneTimeKeyCounts: collector.oneTimeKeyCounts,
                unusedFallbackKeyTypes: collector.fallbackKeyTypes),
            accountData: Self.pushRulesFirst(collector.accountData), presence: collector.presence, defects: collector.defects)
    }

    /// The head as head segments: to-device events in portions of at most `budget.toDeviceEvents`, the last
    /// portion carrying the key metadata and the account data. A head without to-device events is one portion.
    package func units(budget: SegmentBudget) -> [HeadUnit] {
        var portions: [[Decoded<ToDeviceEvent>]] = stride(from: 0, to: toDevice.count, by: budget.toDeviceEvents).map { start in
            Array(toDevice[start..<min(start + budget.toDeviceEvents, toDevice.count)])
        }
        if portions.isEmpty {
            portions = [[]]
        }
        let unknown = KeyMetadata(
            deviceLists: .unknown(.notReportedByServer), oneTimeKeyCounts: .unknown(.notReportedByServer),
            unusedFallbackKeyTypes: .unknown(.notReportedByServer))
        return portions.enumerated().map { index, events in
            let last = index == portions.count - 1
            return HeadUnit(
                segment: HeadSegment(toDevice: events, keyMetadata: last ? keyMetadata : unknown, accountData: last ? accountData : []),
                portion: last ? .complete : .toDeviceOnly, responseToDeviceCount: toDevice.count)
        }
    }

    /// Whether the head carries anything to apply besides the position: a head of nothing shares its transaction
    /// with the first room unit.
    package var isEmpty: Bool {
        toDevice.isEmpty && accountData.isEmpty && !keyMetadata.isReported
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
    /// To-device events.
    var toDevice: [Decoded<ToDeviceEvent>] = []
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

    /// Takes one section.
    mutating func take(_ section: SyncSectionView) {
        switch section {
        case .nextBatch(let token): nextBatch = token
        case .accountData(let events): accountData += events
        case .presence(let events): presence += events
        case .toDevice(let events): toDevice += events
        case .deviceLists(let lists): deviceLists = .known(lists)
        case .oneTimeKeyCounts(let counts): oneTimeKeyCounts = .known(counts)
        case .unusedFallbackKeyTypes(let types): fallbackKeyTypes = .known(types)
        case .malformed(let path, _, let error): defects.append(HeadDefect(path: path, error: error))
        case .room, .unknown: break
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
}
