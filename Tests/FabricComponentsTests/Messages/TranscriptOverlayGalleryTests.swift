import AppKit
import FabricComponents
import Testing

/// The transcript's unread banner, linked-message status, typing line, and unreadable-message explanation.
@MainActor
struct TranscriptOverlayGalleryTests {
    /// The unread banner and typing line leave enough room for their essential words.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func compactBannerAndTypingUseAvailableWidth(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let unread = UnreadSinceBar(markReadTitle: "Mark as Read", font: .systemFont(ofSize: 13), ink: .labelColor, surface: .textBackgroundColor, edge: .separatorColor)
        let motion = TypingDotMotion(duration: 1.2, phases: [0, 0.2, 0.4], opacity: 0.35...1, stillOpacity: 0.6)
        let indicator = TypingIndicatorView(diameter: 4, timing: motion, isMotionReduced: true) { _ in .labelColor }
        let typing = TypingStatusLineView(frame: .zero, indicator: indicator, font: .systemFont(ofSize: 12), ink: .secondaryLabelColor)
        let full = "Mara Willowbrook-Holloway-Riverstone is typing…"
        let long = NSAttributedString(string: full, attributes: [.font: NSFont.systemFont(ofSize: 12)])

        // Act
        unread.show(text: "12 new messages since 9:14 AM")
        typing.show(named: long, compact: "Mara W… is typing…", spoken: String(full.dropLast()))
        let banner = try #require(ComponentGallery.bitmap(size: CGSize(width: 350, height: 28), appearance: appearance) { _ in unread })
        let narrow = try #require(ComponentGallery.bitmap(size: CGSize(width: 170, height: 22), appearance: appearance) { _ in typing })
        let narrowText = typing.words.stringValue
        let wide = try #require(ComponentGallery.bitmap(size: CGSize(width: 400, height: 22), appearance: appearance) { _ in typing })

        // Assert
        #expect(unread.words.frame.maxX < unread.markRead.frame.minX)
        #expect(!unread.markRead.acceptsFirstMouse(for: nil))
        #expect(narrowText == "Mara W… is typing…")
        #expect(typing.words.stringValue == full)
        #expect(typing.accessibilityValue() as? String == String(full.dropLast()))
        try Self.write(banner, name: "unread", appearance: appearance)
        try Self.write(narrow, name: "typing-compact", appearance: appearance)
        try Self.write(wide, name: "typing", appearance: appearance)
    }

    /// The unread banner is solid inside its edge (V2N-21: it lay across the sender line of the row under it, which
    /// printed through the glass): drawn over a red ground, no point inside its capsule is the ground's red.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nothingUnderTheUnreadBannerShowsThrough(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let unread = UnreadSinceBar(markReadTitle: "Mark as Read", font: .systemFont(ofSize: 13), ink: .labelColor, surface: .textBackgroundColor, edge: .separatorColor)
        unread.show(text: "15 new messages since 1:56 PM")
        let size = CGSize(width: 370, height: 48)
        let ground = NSView(frame: NSRect(origin: .zero, size: size))
        ground.wantsLayer = true
        ground.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        unread.frame = NSRect(x: 10, y: 10, width: 350, height: UnreadSinceBar.height)
        ground.addSubview(unread)

        // Act
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ground })
        let scale = CGFloat(picture.pixelsWide) / size.width
        let radius = UnreadSinceBar.height / 2
        let inside = (x: Int((10 + radius) * scale)..<Int((360 - radius) * scale),
                      y: Int((10 + 3) * scale)..<Int((10 + UnreadSinceBar.height - 3) * scale))
        var red = 0
        for x in inside.x {
            for y in inside.y {
                guard let colour = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if colour.redComponent > 0.8 && colour.greenComponent < 0.3 && colour.blueComponent < 0.3 { red += 1 }
            }
        }
        let corner = picture.colorAt(x: Int(3 * scale), y: Int(3 * scale))?.usingColorSpace(.sRGB)

        // Assert
        #expect((corner?.redComponent ?? 0) > 0.8, "the ground is red outside the banner")
        #expect(red == 0, "\(red) points inside the banner show the red under it")
    }

    /// The typing line given the width it asks for draws its whole words on one line (C-120's picture: "Several people
    /// are typing…" showed as "Several people are", the words wrapped inside a field a few points too narrow).
    @Test(arguments: ["Ben Ortiz is typing…", "Ava Chen and Ben Ortiz are typing…", "Several people are typing…"])
    func theTypingLineAtItsOwnWidthShowsItsWholeWords(_ words: String) throws {
        // Arrange
        let motion = TypingDotMotion(duration: 1.2, phases: [0, 0.2, 0.4], opacity: 0.35...1, stillOpacity: 0.6)
        let indicator = TypingIndicatorView(diameter: 4, timing: motion, isMotionReduced: true) { _ in .labelColor }
        let line = TypingStatusLineView(frame: .zero, indicator: indicator, font: .systemFont(ofSize: 12), ink: .secondaryLabelColor)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let named = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style])

        // Act
        line.show(named: named, compact: "Several people are typing…", spoken: words)
        line.frame = NSRect(x: 0, y: 0, width: line.preferredWidth, height: 16)
        line.layoutSubtreeIfNeeded()
        let field = line.words
        let cell = try #require(field.cell)
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: 1000))
        let wanted = cell.cellSize.width

        // Assert
        #expect(field.stringValue == words)
        #expect(needed.height <= field.frame.height + 0.5, "the words wrap: \(needed) in \(field.frame)")
        #expect(wanted <= field.frame.width + 0.5, "the words need \(wanted) of \(field.frame.width)")
    }

    /// B-105: Mark as Read shows a face under the pointer, around words that stay where they rest.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func markAsReadShowsAHoverFace(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let unread = UnreadSinceBar(markReadTitle: "Mark as Read", font: .systemFont(ofSize: 13), ink: .labelColor, surface: .textBackgroundColor, edge: .separatorColor)
        unread.show(text: "12 new messages since 9:14 AM")
        let size = CGSize(width: 350, height: 28)

        // Act
        let rest = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in unread })
        let restFrame = unread.markRead.frame
        unread.markRead.hovered = true
        let hover = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in unread })
        let face = unread.markRead.frame
        let edge = (x: Int((face.minX + 3) * 2), y: Int(size.height))
        let restPixel = rest.colorAt(x: edge.x, y: edge.y)?.usingColorSpace(.deviceRGB)
        let hoverPixel = hover.colorAt(x: edge.x, y: edge.y)?.usingColorSpace(.deviceRGB)

        // Assert
        try Self.write(hover, name: "unread-mark-read-hover", appearance: appearance)
        #expect(face == restFrame)
        #expect(face.maxX - 8 == size.width - UnreadSinceBar.padding)
        #expect(face.minY >= 3 && face.maxY <= size.height - 3)
        #expect(restPixel != nil && hoverPixel != nil && restPixel != hoverPixel)
    }

    /// The linked-message overlay reserves a retry slot only for failed requests.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func linkedMessageStatesOfferRetryOnlyAfterFailure(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let view = TimelineJumpStatusView(retryTitle: "Try Again", ink: .secondaryLabelColor)
        let size = CGSize(width: 300, height: 108)

        // Act
        let files = try [
            (TimelineJumpStatus.loading, "Loading the linked message…"),
            (.notFound, "This message could not be found."),
            (.forbidden, "You cannot see this message."),
            (.failed, "The linked message could not be loaded."),
        ].map { status, text in
            view.show(status, text: text)
            let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
            return (status, image, view.retry.isHidden, view.label.frame, view.retry.frame)
        }
        view.show(.hidden, text: nil)

        // Assert
        #expect(view.isHidden)
        for (status, image, retryHidden, label, retry) in files {
            #expect(retryHidden == (status != .failed))
            #expect(label.minX == 16)
            if status == .failed {
                #expect(retry.minY == label.maxY + 8)
            } else {
                #expect(label.midY == size.height / 2)
            }
            try Self.write(image, name: "jump-\(status)", appearance: appearance)
        }
    }

    /// The popover grows to its wrapped explanation and the offered controls.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func explanationFitsWithZeroOneOrTwoActions(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let importKeys = NSButton(title: "Import Keys…", target: nil, action: nil)
        let recovery = NSButton(title: "Set Up Recovery…", target: nil, action: nil)
        let longImport = NSButton(title: "Import Your Existing Message Keys…", target: nil, action: nil)
        let longRecovery = NSButton(title: "Set Up Secure Message Recovery…", target: nil, action: nil)

        // Act
        let examples = try [[], [importKeys], [importKeys, recovery], [longImport, longRecovery]].enumerated().map { index, buttons in
            let view = MessageExplanationView(
                sentence: "The message keys are unavailable on this Mac. You can import a copy of your keys.",
                font: .systemFont(ofSize: 13), ink: .labelColor, buttons: buttons)
            let image = try #require(ComponentGallery.bitmap(size: view.fittingSize, appearance: appearance) { _ in view })
            return (index, image)
        }

        // Assert
        #expect(examples.allSatisfy { $0.1.pixelsWide == 560 })
        #expect(examples[0].1.pixelsHigh < examples[1].1.pixelsHigh)
        #expect(examples[1].1.pixelsHigh == examples[2].1.pixelsHigh)
        #expect(examples[2].1.pixelsHigh < examples[3].1.pixelsHigh)
        try examples.forEach { try Self.write($0.1, name: "explanation-\($0.0)", appearance: appearance) }
    }

    /// A short transcript stays against the bottom edge while its rows are being measured.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func shortTranscriptKeepsItsBottomEdge(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 180)
        let clip = TimelineClipView(frame: CGRect(origin: .zero, size: size))
        let document = NSView(frame: CGRect(origin: .zero, size: size))
        let message = NSTextField(labelWithString: "The newest message stays visible.")
        message.frame = CGRect(x: 30, y: 4, width: 260, height: 20)
        document.addSubview(message)
        clip.documentView = document
        clip.rowsHeight = { 24 }

        // Act
        let constrained = clip.constrainBoundsRect(clip.bounds)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in clip })

        // Assert
        #expect(constrained.minY == -156)
        #expect(constrained.maxY == 24)
        try Self.write(bitmap, name: "short-transcript", appearance: appearance)
    }

    /// Saves offscreen pictures when the local gallery requests an output directory.
    static func write(_ image: NSBitmapImageRep, name: String, appearance: ComponentGalleryAppearance) throws {
        guard let path = ProcessInfo.processInfo.environment["FABRIC_MESSAGE_GALLERY"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(image.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name)-\(appearance).png"))
    }
}
