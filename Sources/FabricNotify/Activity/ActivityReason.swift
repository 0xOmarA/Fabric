/// Independent reasons for one Activity occurrence. A qualifying message can belong to several views without
/// creating several notifications. The raw bits are persisted in the account store.
package struct ActivityReasons: OptionSet, Sendable, Hashable, Codable {
    package let rawValue: Int64

    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    package static let direct = Self(rawValue: 1 << 0)
    package static let personalMention = Self(rawValue: 1 << 1)
    package static let roomMention = Self(rawValue: 1 << 2)
    package static let groupMention = Self(rawValue: 1 << 3)
    package static let keyword = Self(rawValue: 1 << 4)
    package static let otherHighlight = Self(rawValue: 1 << 5)
    package static let thread = Self(rawValue: 1 << 6)
    package static let roomPost = Self(rawValue: 1 << 7)
    package static let reaction = Self(rawValue: 1 << 8)
    package static let invitation = Self(rawValue: 1 << 9)
    package static let app = Self(rawValue: 1 << 10)
    package static let reminder = Self(rawValue: 1 << 11)
    package static let suggested = Self(rawValue: 1 << 12)
    package static let mentions: Self = [.personalMention, .roomMention, .groupMention, .keyword, .otherHighlight]
    package static let numbered: Self = [.direct, .mentions, .thread, .roomPost, .invitation, .app, .reminder]

    /// The account-wide source settings apply independently to the reasons of each retained occurrence.
    package func visible(with settings: ActivitySources) -> Self {
        var reasons = self
        if !settings.directMessages { reasons.subtract(.direct) }
        if !settings.roomPosts { reasons.subtract(.roomPost) }
        if !settings.reminders { reasons.subtract(.reminder) }
        if !settings.suggestions { reasons.subtract(.suggested) }
        return reasons
    }
}

/// The Activity inbox's inclusion choices, independent of OS notification permissions and push defaults.
package struct ActivitySources: Sendable, Hashable, Codable {
    package var directMessages = true
    package var roomPosts = true
    package var reminders = true
    package var suggestions = false
    package var countThreadReplies = true

    package init() {}
}

/// Which notifications to draw on a rail tile or tab. The exact count is retained beyond the painted 99+ cap.
package enum ActivityBadge: Sendable, Equatable {
    case none
    case dot
    case count(Int)

    package static func unread<S: Sequence>(_ visibleReasons: S, countThreads: Bool) -> Self where S.Element == ActivityReasons {
        var count = 0
        var dot = false
        let numbered = countThreads ? ActivityReasons.numbered : ActivityReasons.numbered.subtracting(.thread)
        for reasons in visibleReasons {
            if !reasons.intersection(numbered).isEmpty {
                count += 1
            } else if reasons.contains(.thread) {
                dot = true
            }
        }
        if count > 0 { return .count(count) }
        return dot ? .dot : .none
    }
}

/// Facts about a supported, visible post at its occurrence, after resolving Matrix content and thread placement.
package struct ActivityPost: Sendable, Equatable {
    package enum Conversation: Sendable, Equatable {
        case room
        case direct
        case groupDirect
    }

    package enum ThreadFollow: Sendable, Equatable {
        case inherit
        case followed
        case off
    }

    package enum Delivery: Sendable, Equatable {
        case all
        case highlights
        case muted
    }

    package var conversation: Conversation = .room
    package var inThread = false
    package var wroteRoot = false
    package var participated = false
    package var followEveryThread = false
    package var follow: ThreadFollow = .inherit
    package var delivery: Delivery = .all
    package var enrolledRoom = false
    package var addressed: ActivityReasons = []
    package var fromConfiguredApp = false
    package var valid = true

    package init() {}

    /// Merges every independent reason after room and thread policy. Source switches can hide those reasons later.
    package var reasons: ActivityReasons {
        guard valid else { return [] }
        let personal = addressed.contains(.personalMention)
        let followed = follow == .followed
            || (follow == .inherit && (conversation == .direct || wroteRoot || participated || personal || followEveryThread))
        var reasons = addressed.intersection(.mentions)
        if inThread, !followed { reasons.subtract([.keyword, .otherHighlight]) }
        if delivery == .muted { reasons.formIntersection(.personalMention) }
        if inThread {
            if followed, delivery != .muted || wroteRoot || follow == .followed {
                reasons.insert(.thread)
            }
        } else if conversation != .room {
            reasons.insert(.direct)
        } else if enrolledRoom, delivery == .all {
            reasons.insert(.roomPost)
        }
        if fromConfiguredApp, !reasons.isEmpty { reasons.insert(.app) }
        return reasons
    }
}
