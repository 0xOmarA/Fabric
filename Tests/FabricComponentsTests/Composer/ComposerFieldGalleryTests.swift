import AppKit
import FabricComponents
import Testing

/// Renders the composer's focus decoration and placeholder for each supported appearance.
@MainActor
struct ComposerFieldGalleryTests {
    /// The blue keyboard halo has four points of coverage outside the field and zero points inside.
    @Test(arguments: ComponentGalleryAppearance.allCases, ComposerFieldFocus.allCases)
    func onlyKeyboardFocusDrawsAnOutsideHalo(appearance: ComponentGalleryAppearance, focus: ComposerFieldFocus) throws {
        // Arrange
        let chrome = ComposerFieldChrome(
            body: { .black },
            outline: { state in state == .keyboard ? .blue : state == .editing ? .green : .red },
            halo: { .blue })
        let field = CGRect(x: 4, y: 4, width: 200, height: 80)
        let backdrop = NSView(frame: CGRect(x: 0, y: 0, width: 208, height: 88))
        backdrop.addSubview(chrome.halo)

        // Act
        chrome.place(in: field, focus: focus)
        let ring = try #require(ComponentGallery.bitmap(size: backdrop.frame.size, appearance: appearance) { _ in backdrop })
        chrome.edge.updateLayer()

        // Assert
        #expect(chrome.container.frame == field)
        #expect(chrome.glass.frame.size == field.size)
        #expect(chrome.body.frame.size == field.size)
        #expect(chrome.edge.frame.size == field.size)
        #expect(chrome.edge.layer?.cornerRadius == 8)
        #expect(chrome.edge.layer?.borderWidth == 1)
        #expect(chrome.edge.layer?.borderColor == (focus == .keyboard ? NSColor.blue : focus == .editing ? .green : .red).cgColor)
        #expect(chrome.halo.isHidden == (focus != .keyboard))
        #expect(ring.pixelsWide == 416 && ring.pixelsHigh == 176)
        #expect(try #require(ring.colorAt(x: 6, y: 80)).alphaComponent == (focus == .keyboard ? 1 : 0))
        #expect(try #require(ring.colorAt(x: 9, y: 80)).alphaComponent == 0)
    }

    /// Native editor state controls the overlay. A quote on an otherwise empty line must hide it too.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func placeholderFollowsTheNativeEditorAndPassesThroughHits(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let overlay = ComposerPlaceholderLabel.overlay()
        let field = CGRect(x: 13, y: 9, width: 190, height: 22)
        overlay.stringValue = "Message"
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 220, height: 80))
        host.addSubview(overlay)

        // Act
        overlay.place(over: field)
        let frame = overlay.frame
        overlay.show(isEmpty: true, startsWithBlock: false, isReplaced: false)
        let empty = overlay.isHidden
        overlay.show(isEmpty: false, startsWithBlock: false, isReplaced: false)
        let typed = overlay.isHidden
        overlay.show(isEmpty: true, startsWithBlock: true, isReplaced: false)
        let block = overlay.isHidden
        overlay.show(isEmpty: true, startsWithBlock: false, isReplaced: true)
        let replaced = overlay.isHidden
        overlay.show(isEmpty: true, startsWithBlock: false, isReplaced: false)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(frame == CGRect(x: 11, y: 9, width: 194, height: 22))
        #expect(!empty && typed && block && replaced)
        #expect(overlay.hitTest(NSPoint(x: frame.midX, y: frame.midY)) == nil)
        #expect(!overlay.isAccessibilityElement())
        #expect(bitmap.pixelsWide == 440)
    }

    /// Ready Send paints the measured green face and accepts an accessibility press, then returns to idle.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sendUsesTheSameFaceForNativeAndAccessibleActivation(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let send = ComposerSendAction(image: nil, label: "Send") { _, ready in
            ContentButtonColours(fill: ready ? .green : nil, ink: .white)
        }
        let size = send.intrinsicContentSize

        // Act
        let idle = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in send })
        let idleReach = send.accessibilityPerformPress()
        send.isTinted = true
        let ready = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in send })
        let readyReach = send.isAccessibilityEnabled()
        let firstClick = send.acceptsFirstMouse(for: nil)
        send.isTinted = false

        // Assert
        #expect(size == CGSize(width: 32, height: 28))
        #expect(try #require(idle.colorAt(x: 12, y: 20)).alphaComponent == 0)
        #expect(try #require(ready.colorAt(x: 12, y: 20)).alphaComponent == 1)
        #expect(!idleReach && readyReach && !firstClick && !send.isAccessibilityEnabled())
    }

    /// Twenty measured choices keep a scrollable document inside the available card.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func maximumPollKeepsEveryChoiceAndBoundsTheViewport(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let list = ComposerPollChoiceList()
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 165))
        host.addSubview(list)

        // Act
        let viewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 16, available: 200)
        list.place(width: 320, bandHeight: 43 + viewport, fields: 20)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsHigh == 330)
        #expect(list.frame == CGRect(x: 0, y: 36, width: 320, height: 32))
        #expect(list.choices.frame.height == 754)
        #expect(list.hasVerticalScroller)
    }

    /// Loading a media reply reserves a 28 pt square and leaves the cancel control inside the same band.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func replyCarriesLoadedMediaInItsOriginalBand(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let close = NSButton(frame: .zero)
        let reply = ComposerReplyContent(close: close, quoteFont: .systemFont(ofSize: 13), quoteInk: .labelColor, glyphInk: .labelColor)
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 16, pixelsHigh: 16))
        let image = try #require(bitmap.cgImage)
        let size = CGSize(width: 270, height: 48)
        let title = NSAttributedString(string: "Replying to Lee")

        // Act
        reply.show(glyph: nil, title: title, quote: "Video", thumbnail: image)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in reply })
        let photo = reply.thumbnail.frame
        let contents = reply.thumbnail.layer?.contents as? CGImage
        let spoken = reply.accessibilityLabel()
        reply.show(glyph: nil, title: title, quote: "Waiting for message", thumbnail: nil)

        // Assert
        #expect(photo == CGRect(x: 37, y: 9.5, width: 28, height: 28))
        #expect(contents === image)
        #expect(reply.thumbnail.isHidden && reply.thumbnail.layer?.contents == nil)
        #expect(spoken == "Replying to Lee: Video")
        #expect(reply.bounds.contains(close.frame))
    }


    /// The compact bar hides Commands and the separator while keeping the 32 pt Send face reachable in RTL.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func toolsKeepTheirMeasuredTargetsWhenCommandsOverflow(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let host = NSView()
        let tools = (0..<4).map { _ in NSButton(frame: .zero) }
        let disc = NSView()
        let rule = NSView()
        let commands = NSButton(frame: .zero)
        let more = NSButton(frame: .zero)
        let send = NSButton(frame: .zero)
        for view in (tools as [NSView]) + [disc, rule, commands, more, send] {
            host.addSubview(view)
        }
        let wide = CGRect(x: 0, y: 0, width: 620, height: 118)
        let narrow = CGRect(x: 0, y: 0, width: 400, height: 118)

        // Act
        ComposerActionStrip.placeTools(
            in: wide, leadingTools: tools, addDisc: disc, commands: commands, more: more, separator: rule, send: send, direction: .leftToRight)
        let regular = (commands.frame, rule.frame, more.isHidden, send.frame)
        ComposerActionStrip.placeTools(
            in: narrow, leadingTools: tools, addDisc: disc, commands: commands, more: more, separator: rule, send: send, direction: .rightToLeft)
        _ = try #require(ComponentGallery.bitmap(size: narrow.size, appearance: appearance) { _ in host })

        // Assert
        #expect(regular.0 == CGRect(x: 150, y: 84, width: 28, height: 28))
        #expect(regular.1 == CGRect(x: 141, y: 88, width: 1, height: 20) && regular.2)
        #expect(regular.3 == CGRect(x: 582, y: 84, width: 32, height: 28))
        #expect(commands.isHidden && rule.isHidden && !more.isHidden)
        #expect(disc.frame == CGRect(x: 363, y: 84, width: 28, height: 28))
        #expect(more.frame == CGRect(x: 235, y: 84, width: 28, height: 28))
        #expect(send.frame == CGRect(x: 6, y: 84, width: 32, height: 28))
    }

    /// Only an actively edited choice paints its one-point outline. An unavailable choice drops the edge.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func onlyTheActiveChoiceDrawsAFocusOutline(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let choice = ComposerPollChoiceField(fill: .white, focusInk: .blue)
        let size = CGSize(width: 140, height: 32)

        // Act
        let idle = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })
        let idleEdge = choice.layer?.borderWidth
        choice.showsFocus = true
        let focused = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })
        choice.updateLayer()
        let edge = choice.layer?.borderWidth
        choice.isEnabled = false
        choice.updateLayer()

        // Assert
        #expect(idle.pixelsHigh == 64 && focused.pixelsHigh == 64)
        #expect(idleEdge == 0 && edge == 1 && choice.layer?.borderWidth == 0)
    }

}
