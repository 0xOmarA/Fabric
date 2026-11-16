internal import AppKit
internal import FabricCore
internal import FabricRichText
internal import FabricTextLayout
internal import Synchronization

/// A custom emote in the composer (DESIGN.md C57 "Custom emotes in the field", `image_packs.md`): one attachment
/// character standing for a pack image, one line high, which the caret steps over and which selects, moves and deletes
/// as one character. Reading the field back gives `RichInline.inlineImage` of kind `customEmote` with the image's `mxc`
/// URI, alt text and title (the shortcode), so the sent message carries `<img data-mx-emoticon src alt title
/// height="32">`; its plain-text form, which a copy puts on the pasteboard, is `:shortcode:`.
///
/// The picture is drawn on demand from `EmoteImageCache.shared`: until the image arrives
/// (`ComposerTextView.loadEmoteImages`) the emote draws a quiet square, then the image fitted into the line's square, so
/// an image that loads later needs a redraw, never a new layout.
///
/// ```swift
/// let emote = EmoteAttachment(source: image.url, alt: "a waving cat", title: "cat_wave")
/// storage.insert(NSAttributedString(attachment: emote), at: caret)
/// ```
nonisolated final class EmoteAttachment: NSTextAttachment {
    /// The image's `mxc` URI.
    let source: MxcUri
    /// The alt text: the image's body, else its shortcode.
    let alt: String
    /// The shortcode, shown as the tooltip and sent as `title`.
    let title: String?

    /// Emotes decode only their own classes.
    override static var supportsSecureCoding: Bool { true }

    /// An emote of `source` with `alt` and `title`.
    init(source: MxcUri, alt: String, title: String?) {
        self.source = source
        self.alt = alt
        self.title = title
        super.init(data: nil, ofType: nil)
        EmoteDrawing.configure(self)
    }

    /// Decodes an emote; a source that is not an `mxc` URI makes none.
    required init?(coder: NSCoder) {
        guard let text = coder.decodeObject(of: NSString.self, forKey: "source") as String?, let source = try? MxcUri(text),
            let alt = coder.decodeObject(of: NSString.self, forKey: "alt") as String?
        else {
            return nil
        }
        self.source = source
        self.alt = alt
        title = coder.decodeObject(of: NSString.self, forKey: "title") as String?
        super.init(data: nil, ofType: nil)
        EmoteDrawing.configure(self)
    }

    /// Encodes the source, the alt text and the title.
    override func encode(with coder: NSCoder) {
        coder.encode(source.rawValue as NSString, forKey: "source")
        coder.encode(alt as NSString, forKey: "alt")
        if let title {
            coder.encode(title as NSString, forKey: "title")
        }
    }

    /// The emote as a value.
    var value: EmoteValue {
        EmoteValue(source: source, alt: alt, title: title)
    }
}

/// A custom emote as a value: its image, alt text and title.
nonisolated struct EmoteValue: Sendable, Hashable {
    /// The image's `mxc` URI.
    let source: MxcUri
    /// The alt text.
    let alt: String
    /// The shortcode, when known.
    let title: String?

    /// The document inline the emote stands for.
    var inline: RichInline {
        .inlineImage(source, alt: UserText(alt), kind: .customEmote(title: title.map { UserText($0) }))
    }

    /// The image as the media repository is asked for it.
    var inlineImage: InlineImage {
        InlineImage(source: source, alt: UserText(alt), kind: .customEmote(title: title.map { UserText($0) }))
    }

    /// Its plain-text form: `:shortcode:`, or the alt text when it has no shortcode.
    var plainText: String {
        title.map { ":\($0):" } ?? alt
    }
}

/// The decoded images of the custom emotes in the app's composers, by image, which every emote of that image draws: a
/// few hundred at most, the oldest dropped first.
nonisolated final class EmoteImageCache: Sendable {
    /// The one cache.
    static let shared = EmoteImageCache()
    /// The most images kept.
    static let limit = 256

    /// The images and their order of arrival.
    private let stored = Mutex<(images: [MxcUri: CGImage], order: [MxcUri])>(([:], []))

    /// An empty cache.
    init() {}

    /// The image of `source`, nil while it loads.
    func image(for source: MxcUri) -> CGImage? {
        stored.withLock { $0.images[source] }
    }

    /// Keeps `image` for `source`.
    func set(_ image: CGImage, for source: MxcUri) {
        stored.withLock { cache in
            if cache.images.updateValue(image, forKey: source) == nil {
                cache.order.append(source)
            }
            while cache.order.count > Self.limit {
                cache.images[cache.order.removeFirst()] = nil
            }
        }
    }
}

/// How an emote looks: the line's square, the image fitted and centred in it, or a quiet rounded square while it loads.
nonisolated private enum EmoteDrawing {
    /// Sets the emote's image and bounds: one line of the composer's text high, sitting on its descender.
    static func configure(_ emote: EmoteAttachment) {
        let font = FabricFont.font(.mentionOther)
        let side = ceil(font.ascender - font.descender)
        let source = emote.source
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let drawn = EmoteImageCache.shared.image(for: source), drawn.width > 0, drawn.height > 0, let context = NSGraphicsContext.current?.cgContext else {
                NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
                return true
            }
            let scale = min(rect.width / CGFloat(drawn.width), rect.height / CGFloat(drawn.height))
            let size = CGSize(width: CGFloat(drawn.width) * scale, height: CGFloat(drawn.height) * scale)
            context.draw(drawn, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            return true
        }
        image.cacheMode = .never
        image.accessibilityDescription = emote.alt
        emote.image = image
        emote.bounds = NSRect(x: 0, y: font.descender, width: side, height: side)
    }
}
