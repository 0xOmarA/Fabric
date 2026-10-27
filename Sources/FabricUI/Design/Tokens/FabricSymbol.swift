package import AppKit

/// The symbol table of DESIGN.md 2.8: each job Fabric shows a symbol for, and the SF Symbol it uses. Every symbol is
/// the system's; Fabric ships no icon images besides its app icon.
///
/// The raw value is the job's name in code; `name` is the SF Symbol, which the token test compares with the table.
nonisolated package enum SymbolRole: String, CaseIterable, Sendable {
    /// Compose (toolbar).
    case compose
    /// Filter (toolbar over the sidebar; Details Photos filter).
    case filter
    /// Search (search field, empty search state).
    case search
    /// Show sidebar (toolbar while the sidebar is collapsed).
    case showSidebar
    /// Video Call (toolbar).
    case videoCall
    /// Voice Call (toolbar).
    case voiceCall
    /// Video Call in a details circle.
    case videoCallFilled
    /// Voice Call in a details circle.
    case voiceCallFilled
    /// The title chip's details chevron.
    case detailsChevron
    /// The composer's add circle; Members Add.
    case add
    /// The composer's emoji circle.
    case emoji
    /// Add menu: Photos….
    case addPhotos
    /// Add menu: Stickers.
    case addStickers
    /// Add menu: Files….
    case addFiles
    /// Add menu: Location; the location card.
    case location
    /// Add menu: Poll.
    case addPoll
    /// Filter menu: the Messages scope.
    case scopeMessages
    /// Filter menu: Unread.
    case filterUnread
    /// Filter menu: People.
    case filterPeople
    /// Filter menu: Mentions; the mention jump and the sidebar's mention mark; the empty Mentions list.
    case mention
    /// Filter menu: Tags.
    case filterTags
    /// Go Up (floating button).
    case goUp
    /// Jump to latest (floating capsule).
    case jumpToLatest
    /// Mark as Unread.
    case markUnread
    /// Mark as Read.
    case markRead
    /// Hide Alerts.
    case hideAlerts
    /// Show Alerts.
    case showAlerts
    /// A muted row's mark.
    case muted
    /// Pin.
    case pin
    /// Unpin.
    case unpin
    /// A favourite beyond nine pins.
    case pinned
    /// Tapback Details….
    case tapbackDetails
    /// Reply…; the photo grid's Reply.
    case reply
    /// Reply in Thread….
    case replyInThread
    /// Share….
    case share
    /// Copy.
    case copy
    /// Delete.
    case delete
    /// Close (details panel, edit cancel, sheets).
    case close
    /// Confirm an edit.
    case confirmEdit
    /// Not delivered.
    case notDelivered
    /// Warning, degraded.
    case warning
    /// Verified.
    case verified
    /// Encrypted.
    case encrypted
    /// Unencrypted.
    case unencrypted
    /// Waiting for keys.
    case waitingForKeys
    /// Undecryptable.
    case undecryptable
    /// Authenticity warning beside a bubble.
    case authenticityWarning
    /// Another person's request to verify, on its card: a person and a shield, not the verified seal the person has not
    /// earned yet.
    case verificationRequest
    /// Tapback: heart.
    case tapbackHeart
    /// Tapback: thumbs up.
    case tapbackThumbsUp
    /// Tapback: thumbs down.
    case tapbackThumbsDown
    /// Tapback: exclamation.
    case tapbackExclamation
    /// Tapback: question.
    case tapbackQuestion
    /// The photo pile's label.
    case photoPile
    /// The photo grid's back circle.
    case back
    /// Save (photo grid, file cards).
    case save
    /// A poll option not voted.
    case pollUnvoted
    /// Store unavailable.
    case storeUnavailable
    /// Offline.
    case offline
    /// A laptop in the device list.
    case deviceLaptop
    /// A desktop in the device list.
    case deviceDesktop
    /// A phone in the device list.
    case devicePhone
    /// A Settings button that opens the server's website.
    case opensWebsite
    /// An email address.
    case contactEmail
    /// A phone number.
    case contactPhone
    /// Settings pane: General.
    case paneGeneral
    /// Settings pane: Accounts.
    case paneAccounts
    /// Settings pane: Notifications.
    case paneNotifications
    /// Settings pane: Privacy & Security.
    case panePrivacy
    /// Settings pane: Media.
    case paneMedia
    /// Settings pane: Calls.
    case paneCalls
    /// Settings pane: Storage.
    case paneStorage
    /// Settings pane: Advanced.
    case paneAdvanced
    /// Call: microphone on.
    case microphone
    /// Call: microphone off.
    case microphoneOff
    /// Call: camera on.
    case camera
    /// Call: camera off.
    case cameraOff
    /// Call: share screen.
    case shareScreen
    /// Call: more.
    case more
    /// Call: hang up.
    case hangUp
    /// A QR code.
    case qrCode
    /// Scan a QR code.
    case qrScan
    /// Recovery key.
    case recoveryKey
    /// Retry.
    case retry
    /// A person without a name or initials (C1).
    case personPlaceholder
    /// A room without a name (C1).
    case roomPlaceholder

    /// The SF Symbol's name.
    package var name: String {
        switch self {
        case .compose: "square.and.pencil"
        case .filter: "line.3.horizontal.decrease"
        case .search, .tapbackDetails: "magnifyingglass"
        case .showSidebar: "sidebar.left"
        case .videoCall: "video"
        case .voiceCall, .contactPhone: "phone"
        case .videoCallFilled, .camera: "video.fill"
        case .voiceCallFilled: "phone.fill"
        case .detailsChevron: "chevron.right"
        case .add: "plus"
        case .emoji: "face.smiling"
        case .addPhotos: "photo.on.rectangle"
        case .addStickers: "seal"
        case .addFiles: "doc"
        case .location: "location.fill"
        case .addPoll: "list.bullet"
        case .scopeMessages: "bubble.left.and.bubble.right"
        case .filterUnread: "message.badge"
        case .filterPeople: "person.2"
        case .mention: "at"
        case .filterTags: "tag"
        case .goUp: "chevron.up"
        case .jumpToLatest: "arrow.down"
        case .markUnread: "message.badge.filled.fill"
        case .markRead: "message.fill"
        case .hideAlerts: "bell.slash.fill"
        case .showAlerts: "bell.fill"
        case .muted: "bell.slash"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .pinned: "pin.fill"
        case .reply: "arrowshape.turn.up.left"
        case .replyInThread: "bubble.left.and.text.bubble.right"
        case .share: "square.and.arrow.up"
        case .copy: "document.on.document"
        case .delete: "trash"
        case .close: "xmark"
        case .confirmEdit: "checkmark"
        case .notDelivered: "exclamationmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .verified: "checkmark.seal.fill"
        case .encrypted: "lock.fill"
        case .unencrypted: "lock.open"
        case .waitingForKeys: "lock.circle.dotted"
        case .undecryptable: "lock.slash"
        case .authenticityWarning: "exclamationmark.shield"
        case .verificationRequest: "person.badge.shield.checkmark"
        case .tapbackHeart: "heart.fill"
        case .tapbackThumbsUp: "hand.thumbsup.fill"
        case .tapbackThumbsDown: "hand.thumbsdown.fill"
        case .tapbackExclamation: "exclamationmark.2"
        case .tapbackQuestion: "questionmark"
        case .photoPile: "square.grid.2x2.fill"
        case .back: "chevron.left"
        case .save: "square.and.arrow.down"
        case .pollUnvoted: "circle"
        case .storeUnavailable: "externaldrive.badge.exclamationmark"
        case .offline: "wifi.slash"
        case .deviceLaptop: "laptopcomputer"
        case .deviceDesktop: "desktopcomputer"
        case .devicePhone: "iphone"
        case .opensWebsite: "arrow.up.forward.app"
        case .contactEmail: "envelope"
        case .paneGeneral: "gearshape"
        case .paneAccounts: "at"
        case .paneNotifications: "bell.badge"
        case .panePrivacy: "lock.shield"
        case .paneMedia: "photo.on.rectangle"
        case .paneCalls: "video"
        case .paneStorage: "internaldrive"
        case .paneAdvanced: "ellipsis.circle"
        case .microphone: "mic.fill"
        case .microphoneOff: "mic.slash.fill"
        case .cameraOff: "video.slash.fill"
        case .shareScreen: "rectangle.on.rectangle"
        case .more: "ellipsis"
        case .hangUp: "phone.down.fill"
        case .qrCode: "qrcode"
        case .qrScan: "qrcode.viewfinder"
        case .recoveryKey: "key.fill"
        case .retry: "arrow.clockwise"
        case .personPlaceholder: "person.fill"
        case .roomPlaceholder: "person.2.fill"
        }
    }

    /// How the symbol renders by default (DESIGN.md 2.8's rendering rules): template on glass, in toolbars and menus;
    /// palette or multicolour for status; hierarchical in lists.
    package var rendering: SymbolRendering {
        switch self {
        case .notDelivered: .palette([.white, .failure])
        case .warning: .multicolour
        case .verified: .palette([.white, .accent])
        case .contactEmail, .contactPhone, .deviceLaptop, .deviceDesktop, .devicePhone: .hierarchical
        default: .template
        }
    }
}

/// How a symbol's layers take colour.
nonisolated package enum SymbolRendering: Sendable, Hashable {
    /// One colour from the context (a template image).
    case template
    /// The symbol's layers in one colour at falling opacities.
    case hierarchical
    /// Each layer in a colour role, in order.
    case palette([ColourRole])
    /// The symbol's own colours.
    case multicolour
}

/// Images of the symbol roles (DESIGN.md 2.8).
///
/// ```swift
/// button.image = FabricSymbol.image(.compose)
/// mark.image = FabricSymbol.image(.notDelivered, pointSize: 13, weight: .semibold)
/// ```
nonisolated package enum FabricSymbol {
    /// The image of `role`, with its default rendering, at the point size and weight of the adjacent text when given.
    package static func image(_ role: SymbolRole, pointSize: CGFloat? = nil, weight: FontWeight = .regular, scale: NSImage.SymbolScale = .medium)
        -> NSImage?
    {
        guard let base = NSImage(systemSymbolName: role.name, accessibilityDescription: nil) else {
            return nil
        }
        var configuration = pointSize.map { NSImage.SymbolConfiguration(pointSize: $0, weight: weight.appKit, scale: scale) }
            ?? NSImage.SymbolConfiguration(scale: scale)
        switch role.rendering {
        case .template:
            break
        case .hierarchical:
            configuration = configuration.applying(NSImage.SymbolConfiguration(hierarchicalColor: FabricColor.color(.label)))
        case .palette(let roles):
            configuration = configuration.applying(NSImage.SymbolConfiguration(paletteColors: roles.map(FabricColor.color)))
        case .multicolour:
            configuration = configuration.applying(.preferringMulticolor())
        }
        let image = base.withSymbolConfiguration(configuration) ?? base
        if case .template = role.rendering {
            image.isTemplate = true
        }
        return image
    }

    /// The name of `role`'s symbol, for APIs that take a name (SwiftUI's `Image(systemName:)`, `Label`).
    package static func name(_ role: SymbolRole) -> String {
        role.name
    }
}
