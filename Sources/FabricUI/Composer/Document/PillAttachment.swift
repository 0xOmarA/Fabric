internal import AppKit
internal import FabricCore
internal import FabricRichText

/// A mention in the composer: one attachment character standing for a user, room, event or `@room`
/// (ES 1.8.6 rule 5, RENDER-10).
///
/// It conforms to `NSSecureCoding` with its target and display text encoded, so it survives the text system's own
/// copies (undo, drag inside the view) and archiving. Its plain-text form, for the general pasteboard and Services,
/// is the display text; Fabric's own copies use a private pasteboard type that keeps the target
/// (`ComposerPasteboard`). The pill is drawn as an image of its display text, so it is one indivisible glyph that
/// the caret steps over, and Markdown shortcuts treat it as opaque.
///
/// ```swift
/// let pill = PillAttachment(target: .user(alice), displayText: "Alice")
/// storage.insert(NSAttributedString(attachment: pill), at: caret)
/// ```
nonisolated final class PillAttachment: NSTextAttachment {
    /// What the pill points at.
    let target: MentionTarget
    /// The text the pill shows, which is also its plain-text form.
    let displayText: String

    /// Pills decode only their own classes.
    override static var supportsSecureCoding: Bool { true }

    /// A pill for `target` showing `displayText`.
    init(target: MentionTarget, displayText: String) {
        self.target = target
        self.displayText = displayText
        super.init(data: nil, ofType: nil)
        PillDrawing.configure(self)
    }

    /// Decodes a pill; an undecodable target makes no pill.
    required init?(coder: NSCoder) {
        guard let display = coder.decodeObject(of: NSString.self, forKey: PillCodingKey.display) as String?,
            let target = PillTargetCoding.decode(coder)
        else {
            return nil
        }
        self.target = target
        displayText = display
        super.init(data: nil, ofType: nil)
        PillDrawing.configure(self)
    }

    /// Encodes the target and the display text.
    override func encode(with coder: NSCoder) {
        coder.encode(displayText as NSString, forKey: PillCodingKey.display)
        PillTargetCoding.encode(target, into: coder)
    }

    /// The document inline the pill stands for.
    var inline: RichInline {
        .mention(target, [.text(displayText)])
    }
}

/// The keys a pill archives under.
nonisolated private enum PillCodingKey {
    /// The display text.
    static let display = "display"
    /// The target's kind: `user`, `room`, `event` or `roomNotification`.
    static let kind = "kind"
    /// The user, room ID or room alias.
    static let identifier = "identifier"
    /// The event ID of an event target.
    static let event = "event"
    /// The routing servers of a room or event target.
    static let via = "via"
}

/// Archiving of a pill's target as its identifier strings, each validated again when decoded.
nonisolated private enum PillTargetCoding {
    /// Writes `target`.
    static func encode(_ target: MentionTarget, into coder: NSCoder) {
        switch target {
        case .user(let user):
            coder.encode("user" as NSString, forKey: PillCodingKey.kind)
            coder.encode(user.rawValue as NSString, forKey: PillCodingKey.identifier)
        case .room(let room, let via):
            coder.encode("room" as NSString, forKey: PillCodingKey.kind)
            coder.encode(room.rawValue as NSString, forKey: PillCodingKey.identifier)
            coder.encode(via.map(\.rawValue) as NSArray, forKey: PillCodingKey.via)
        case .event(let room, let event, let via):
            coder.encode("event" as NSString, forKey: PillCodingKey.kind)
            coder.encode(room.rawValue as NSString, forKey: PillCodingKey.identifier)
            coder.encode(event.rawValue as NSString, forKey: PillCodingKey.event)
            coder.encode(via.map(\.rawValue) as NSArray, forKey: PillCodingKey.via)
        case .roomNotification:
            coder.encode("roomNotification" as NSString, forKey: PillCodingKey.kind)
        }
    }

    /// Reads a target; any invalid part makes the whole target unreadable.
    static func decode(_ coder: NSCoder) -> MentionTarget? {
        let kind = coder.decodeObject(of: NSString.self, forKey: PillCodingKey.kind) as String?
        let identifier = coder.decodeObject(of: NSString.self, forKey: PillCodingKey.identifier) as String?
        let event = coder.decodeObject(of: NSString.self, forKey: PillCodingKey.event) as String?
        let viaNames = coder.decodeArrayOfObjects(ofClass: NSString.self, forKey: PillCodingKey.via)?.map { $0 as String } ?? []
        let via = viaNames.compactMap { try? ServerName($0) }
        guard via.count == viaNames.count else {
            return nil
        }
        switch kind {
        case "user": return identifier.flatMap { try? UserId($0) }.map(MentionTarget.user)
        case "room": return identifier.flatMap(room).map { MentionTarget.room($0, via: via) }
        case "event":
            guard let room = identifier.flatMap(room), let event = event.flatMap({ try? EventId($0) }) else {
                return nil
            }
            return .event(room, event, via: via)
        case "roomNotification": return .roomNotification
        default: return nil
        }
    }

    /// A room ID or alias by its sigil.
    private static func room(_ text: String) -> RoomOrAlias? {
        switch text.first {
        case "!": (try? RoomId(text)).map(RoomOrAlias.id)
        case "#": (try? RoomAlias(text)).map(RoomOrAlias.alias)
        default: nil
        }
    }
}

/// How a pill looks: its display text on a rounded capsule, one glyph sitting on the baseline.
nonisolated private enum PillDrawing {
    /// Horizontal padding inside the capsule.
    static let padding = 5.0

    /// Sets the pill's image and bounds.
    static func configure(_ pill: PillAttachment) {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.controlAccentColor]
        let text = pill.displayText as NSString
        let textSize = text.size(withAttributes: attributes)
        let size = NSSize(width: ceil(textSize.width + padding * 2), height: ceil(font.ascender - font.descender + 2))
        pill.image = NSImage(size: size, flipped: false) { rect in
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            text.draw(at: NSPoint(x: padding, y: 1), withAttributes: attributes)
            return true
        }
        pill.bounds = NSRect(x: 0, y: font.descender - 1, width: size.width, height: size.height)
    }
}
