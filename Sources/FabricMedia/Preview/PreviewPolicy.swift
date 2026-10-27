package import FabricAPI

/// The only decision point for URL previews (ES 1.5.8, MEDIA-08).
///
/// | Room encryption | Decision |
/// |-----------------|----------|
/// | encrypted or unknown | never request: the URL would leak to the homeserver |
/// | unencrypted | request when the global setting is on and the room has not turned previews off; the first URL outside code only |
///
/// A guest's token never previews (`PreviewSkip.guestAccount`, EI 1.36, ES 1.4.7): `preview_url` is not on
/// `guest_access.md`'s list, so the decision takes the token's access before anything else.
///
/// A request needs a `PreviewPermit`, which only this policy creates, so no code path can fetch a preview
/// for an encrypted room by forgetting to ask.
///
/// ```swift
/// if case .request(let permit) = PreviewPolicy.decide(room: .unencrypted, setting: .on, roomSetting: .allowed, access: .member, links: links) {
///     let outcome = await repository.linkPreview(permit)
/// }
/// ```
package enum PreviewPolicy {
    /// The decision for a message with `links` (in order of appearance) in a room with `room` encryption, for an account
    /// whose token has `access`.
    package static func decide(
        room: PreviewRoomEncryption, setting: LinkPreviewSetting, roomSetting: RoomPreviewSetting, access: TokenAccess, links: [MessageLink]
    ) -> PreviewDecision {
        if case .guest = access {
            return .skip(.guestAccount)
        }
        switch (room, setting, roomSetting) {
        case (.encrypted, _, _): return .skip(.roomEncrypted)
        case (.unknown, _, _): return .skip(.roomEncryptionUnknown)
        case (.unencrypted, .off, _): return .skip(.settingOff)
        case (.unencrypted, .on, .turnedOff): return .skip(.roomTurnedOff)
        case (.unencrypted, .on, .allowed):
            guard let first = links.first(where: { $0.placement == .prose }) else {
                return .skip(.noLink)
            }
            guard let url = try? PreviewURL(first.text) else {
                return .skip(.notHTTP)
            }
            return .request(PreviewPermit(url: url))
        }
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

/// The setting "Link previews in unencrypted rooms" (default on).
package enum LinkPreviewSetting: Sendable, Hashable, CaseIterable {
    /// Previews are shown.
    case on
    /// Previews are never requested.
    case off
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
    /// Inside inline code or a code block; never previewed.
    case code
}

/// The policy's answer.
package enum PreviewDecision: Sendable, Hashable {
    /// Request the preview of the permitted URL.
    case request(PreviewPermit)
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

/// Why no preview is requested.
package enum PreviewSkip: Sendable, Hashable {
    /// The account is a guest's: `preview_url` is not on `guest_access.md`'s list.
    case guestAccount
    /// The room is encrypted.
    case roomEncrypted
    /// The room's encryption is not known yet.
    case roomEncryptionUnknown
    /// The global setting is off.
    case settingOff
    /// The room turned previews off.
    case roomTurnedOff
    /// No link outside code.
    case noLink
    /// The first link is not an absolute `http` or `https` URL.
    case notHTTP
}
