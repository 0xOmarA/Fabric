package import FabricAPI

/// The only decision point for URL previews (ES 1.5.8, MEDIA-08).
///
/// | Room encryption | Decision |
/// |-----------------|----------|
/// | unknown | never request: the room may be encrypted |
/// | encrypted | request only when the person turned on previews in encrypted rooms as well as previews at all: asking the homeserver for a preview tells it a URL from an encrypted message |
/// | unencrypted | request when previews are on (the default) and the room has not turned them off |
///
/// A request covers at most `mostCards` distinct `http` or `https` links outside code and spoilers, in order of
/// appearance.
///
/// A guest's token never previews (`PreviewSkip.guestAccount`, EI 1.36, ES 1.4.7): `preview_url` is not on
/// `guest_access.md`'s list, so the decision takes the token's access before anything else.
///
/// A request needs a `PreviewPermit`, which only this policy creates, so no code path can fetch a preview
/// for an encrypted room by forgetting to ask.
///
/// ```swift
/// if case .request(let permits) = PreviewPolicy.decide(room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: links) {
///     for permit in permits { let outcome = await repository.linkPreview(permit) }
/// }
/// ```
package enum PreviewPolicy {
    /// The most previews one message shows.
    package static let mostCards = 3

    /// The decision for a message with `links` (in order of appearance) in a room with `room` encryption, for an account
    /// whose token has `access`.
    package static func decide(
        room: PreviewRoomEncryption, settings: LinkPreviewSettings, roomSetting: RoomPreviewSetting, access: TokenAccess, links: [MessageLink]
    ) -> PreviewDecision {
        if case .guest = access {
            return .skip(.guestAccount)
        }
        switch (room, settings.shown, settings.inEncryptedRooms) {
        case (.unknown, _, _): return .skip(.roomEncryptionUnknown)
        case (.encrypted, .off, _), (.encrypted, .on, .off): return .skip(.roomEncrypted)
        case (.unencrypted, .off, _): return .skip(.settingOff)
        case (.encrypted, .on, .on), (.unencrypted, .on, _): break
        }
        if case .turnedOff = roomSetting {
            return .skip(.roomTurnedOff)
        }
        let prose = links.filter { $0.placement == .prose }
        guard !prose.isEmpty else {
            return .skip(.noLink)
        }
        var urls: [PreviewURL] = []
        for link in prose {
            guard let url = try? PreviewURL(link.text), !urls.contains(url) else {
                continue
            }
            urls.append(url)
            if urls.count == mostCards {
                break
            }
        }
        guard let first = urls.first else {
            return .skip(.notHTTP)
        }
        return .request(PreviewPermits(first: PreviewPermit(url: first), rest: urls.dropFirst().map(PreviewPermit.init(url:))))
    }
}

/// A room's encryption as the preview policy sees it: DC's sticky tri-state (DC 9.4) without its evidence,
/// because FabricMedia sits below the module that defines it.
package enum PreviewRoomEncryption: Sendable, Hashable, CaseIterable {
    /// No authoritative state seen yet.
    case unknown
    /// Confirmed unencrypted.
    case unencrypted
    /// Encrypted.
    case encrypted
}

/// One of the two link preview settings.
package enum LinkPreviewSetting: Sendable, Hashable, CaseIterable {
    /// Previews are shown.
    case on
    /// Previews are never requested.
    case off
}

/// The person's link preview settings (Settings › Messages & Media › Link previews), kept on this Mac.
package struct LinkPreviewSettings: Sendable, Hashable {
    /// "Show link previews": on by default; off, no message anywhere asks for a preview.
    package var shown: LinkPreviewSetting
    /// "Also in encrypted conversations": off by default; on (with `shown`), messages of encrypted rooms ask the
    /// homeserver for previews too, which tells it the links of those messages.
    package var inEncryptedRooms: LinkPreviewSetting

    /// The defaults: previews in unencrypted rooms only.
    package static let standard = LinkPreviewSettings(shown: .on, inEncryptedRooms: .off)

    /// Settings of their parts.
    package init(shown: LinkPreviewSetting, inEncryptedRooms: LinkPreviewSetting) {
        self.shown = shown
        self.inEncryptedRooms = inEncryptedRooms
    }

    /// The settings two stored values stand for, as the app's user defaults hold them: a missing value, or one that is
    /// not a Boolean, is the default (`standard`), so encrypted conversations stay without previews until the person
    /// turns that on.
    package init(storedShown: Any?, storedInEncryptedRooms: Any?) {
        shown = ((storedShown as? Bool) ?? true) ? .on : .off
        inEncryptedRooms = ((storedInEncryptedRooms as? Bool) ?? false) ? .on : .off
    }
}

/// Whether a room turned previews off.
package enum RoomPreviewSetting: Sendable, Hashable, CaseIterable {
    /// The room allows them.
    case allowed
    /// The room turned them off.
    case turnedOff
}

/// A link found in a message body.
package struct MessageLink: Sendable, Hashable {
    /// The link's URL text.
    package let text: String
    /// Where it appeared.
    package let placement: LinkPlacement

    /// A link.
    package init(text: String, placement: LinkPlacement) {
        self.text = text
        self.placement = placement
    }
}

/// Where a link appeared in a message.
package enum LinkPlacement: Sendable, Hashable {
    /// In the message's text.
    case prose
    /// Inside inline code, a code block or a spoiler; never previewed.
    case code
}

/// The policy's answer.
package enum PreviewDecision: Sendable, Hashable {
    /// Request the previews of the permitted URLs.
    case request(PreviewPermits)
    /// Request nothing.
    case skip(PreviewSkip)
}

/// Permission to request one preview; only `PreviewPolicy` creates it.
package struct PreviewPermit: Sendable, Hashable {
    /// The page to preview.
    package let url: PreviewURL

    /// A permit for `url`.
    fileprivate init(url: PreviewURL) {
        self.url = url
    }
}

/// The permits of one message: one to `PreviewPolicy.mostCards` distinct URLs, in the order the message shows them.
package struct PreviewPermits: Sendable, Hashable {
    /// The first.
    private let first: PreviewPermit
    /// The others.
    private let rest: [PreviewPermit]

    /// Permits of their parts; only `PreviewPolicy` creates them.
    fileprivate init(first: PreviewPermit, rest: [PreviewPermit]) {
        self.first = first
        self.rest = rest
    }

    /// Every permit, in order: never empty.
    package var all: [PreviewPermit] {
        [first] + rest
    }
}

/// Why no preview is requested.
package enum PreviewSkip: Sendable, Hashable {
    /// The account is a guest's: `preview_url` is not on `guest_access.md`'s list.
    case guestAccount
    /// The room is encrypted and the person has not turned on previews in encrypted rooms.
    case roomEncrypted
    /// The room's encryption is not known yet.
    case roomEncryptionUnknown
    /// The global setting is off.
    case settingOff
    /// The room turned previews off.
    case roomTurnedOff
    /// No link outside code.
    case noLink
    /// No link outside code is an absolute `http` or `https` URL.
    case notHTTP
}
