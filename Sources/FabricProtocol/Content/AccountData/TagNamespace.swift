/// What a room tag's name means under the tag namespaces of the spec (`tags.md`, "Room Tagging"), so the room list
/// files a room under the tags Fabric understands and shows each user-defined tag by its display name.
///
/// The rules, in the order they are applied:
/// - a name longer than 255 bytes is ignored (the spec says a name MUST NOT exceed that, so no client wrote it);
/// - `m.favourite`, `m.lowpriority` and `m.server_notice` are the tags Fabric understands;
/// - any other `m.*` name is ignored ("Clients must ignore any tags in this namespace they don't understand");
/// - `u.<name>` is a user tag whose display name is `<name>` (`u.a.b` is "a.b"); a bare `u.` has no display name
///   and is ignored, since there is nothing to show;
/// - a name in the `tld.name.*` form, three or more dot-separated segments whose first two are not empty, belongs
///   to another client's namespace and is ignored (Fabric defines no namespace of its own);
/// - every other non-empty name is a user tag whose display name is the name as written: `work`, and also a bare
///   name with one dot (`work.home`) or with empty leading segments (`.x`, `a..b`), which are not `tld.name.*`;
/// - the empty name is ignored.
///
/// ```swift
/// switch TagName(wireValue: "u.work").meaning {
/// case .user(let tag): tag.displayName      // "work"
/// case .favourite, .lowPriority, .serverNotice, .ignored: ...
/// }
/// ```
package enum TagMeaning: Sendable, Hashable {
    /// `m.favourite`.
    case favourite
    /// `m.lowpriority`.
    case lowPriority
    /// `m.server_notice`.
    case serverNotice
    /// A user-defined tag.
    case user(UserTag)
    /// A tag Fabric must not show, for this reason.
    case ignored(IgnoredTag)
}

/// Why a tag name is ignored.
package enum IgnoredTag: Sendable, Hashable {
    /// An `m.*` name the spec does not define for Fabric.
    case unknownMatrixTag
    /// A `tld.name.*` name of another client's namespace.
    case otherNamespace
    /// The name gives no display name: empty, or a bare `u.`.
    case noDisplayName
    /// The name is longer than the spec's 255 bytes.
    case tooLong
}

/// A user-defined tag as the list shows it: the name on the wire and the display name the spec derives from it.
package struct UserTag: Sendable, Hashable {
    /// The tag's name in `m.tag`, which edits and the per-tag query use.
    package let name: TagName
    /// The name shown: the part after `u.`, or the whole name of a tag with no namespace.
    package let displayName: String

    /// A user tag from its parts.
    package init(name: TagName, displayName: String) {
        self.name = name
        self.displayName = displayName
    }
}

extension TagName {
    /// The longest tag name the spec allows, in UTF-8 bytes (`tags.md`).
    package static let maximumBytes = 255

    /// What the name means under the spec's namespaces (`TagMeaning`).
    package var meaning: TagMeaning {
        switch self {
        case .favourite: return .favourite
        case .lowPriority: return .lowPriority
        case .serverNotice: return .serverNotice
        case .unknown(let name): return Self.meaning(ofUnknown: name, tag: self)
        }
    }

    /// The meaning of a name no known case has.
    private static func meaning(ofUnknown name: String, tag: TagName) -> TagMeaning {
        guard name.utf8.count <= maximumBytes else {
            return .ignored(.tooLong)
        }
        if name.hasPrefix("m.") {
            return .ignored(.unknownMatrixTag)
        }
        if name.hasPrefix("u.") {
            let display = String(name.dropFirst(2))
            return display.isEmpty ? .ignored(.noDisplayName) : .user(UserTag(name: tag, displayName: display))
        }
        let segments = name.split(separator: ".", omittingEmptySubsequences: false)
        if segments.count >= 3, !segments[0].isEmpty, !segments[1].isEmpty {
            return .ignored(.otherNamespace)
        }
        return name.isEmpty ? .ignored(.noDisplayName) : .user(UserTag(name: tag, displayName: name))
    }
}

/// The name of a user tag Fabric writes: `u.` and the display name the user typed, at most 255 bytes in all, so an
/// edit can never put a name on the server that the spec forbids (`tags.md`).
///
/// ```swift
/// let tag = try UserTagName(displayName: "Work")    // TagName.unknown("u.Work")
/// ```
package struct UserTagName: Sendable, Hashable {
    /// The tag name, `u.<display name>`.
    package let tag: TagName

    /// The name of a new user tag shown as `displayName`.
    package init(displayName: String) throws(UserTagNameError) {
        guard !displayName.isEmpty else {
            throw .empty
        }
        let name = "u." + displayName
        let bytes = name.utf8.count
        guard bytes <= TagName.maximumBytes else {
            throw .tooLong(bytes: bytes)
        }
        tag = .unknown(name)
    }
}

/// Why a user tag name cannot be written.
package enum UserTagNameError: Error, Sendable, Equatable {
    /// The display name is empty.
    case empty
    /// `u.` and the display name take this many bytes, more than the spec's 255.
    case tooLong(bytes: Int)
}
