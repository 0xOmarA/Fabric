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
        let unread = UnreadSinceBar(markReadTitle: "Mark as Read", font: .systemFont(ofSize: 13), ink: .labelColor)
        let indicator = NSTextField(labelWithString: "•••")
        indicator.sizeToFit()
        let typing = TypingIndicatorView(frame: .zero, indicator: indicator, font: .systemFont(ofSize: 12), ink: .secondaryLabelColor)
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

    /// The clip hides the banner's covered region without scrolling the document.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func unreadCoverKeepsTheDocumentOffset(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let clip = TimelineClipView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 500))
        let preceding = NSTextField(labelWithString: "This line is behind the unread banner.")
        preceding.frame = CGRect(x: 30, y: 245, width: 260, height: 20)
        let first = NSTextField(labelWithString: "The first unread message stays visible.")
        first.frame = CGRect(x: 30, y: 185, width: 260, height: 20)
        document.addSubview(preceding)
        document.addSubview(first)
        clip.documentView = document
        clip.scroll(to: CGPoint(x: 0, y: 100))
        let before = clip.bounds.origin

        // Act
        clip.coverTop(56)
        clip.layoutSubtreeIfNeeded()
        let occupied = clip.layer?.mask?.frame.height
        let bitmap = try #require(ComponentGallery.bitmap(size: clip.bounds.size, appearance: appearance) { _ in clip })
        clip.coverTop(0)

        // Assert
        #expect(clip.bounds.origin == before)
        #expect(occupied == 124)
        #expect(clip.layer?.mask == nil)
        try Self.write(bitmap, name: "unread-clip", appearance: appearance)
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
