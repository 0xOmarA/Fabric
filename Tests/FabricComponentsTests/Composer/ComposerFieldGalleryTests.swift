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
        #expect(try #require(ring.colorAt(x: 2, y: 80)).alphaComponent == (focus == .keyboard ? 1 : 0))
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

    /// The Add action keeps its target while Location owns its busy face.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func addActionKeepsItsTargetWhileLocationIsReading(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        let action = ComposerIconAction(image: plus, ink: .labelColor, label: "Add", tooltip: nil)
        let target = CGSize(width: 28, height: 28)

        // Act
        action.showActivity("Finding your location…")
        let waiting = try #require(ComponentGallery.bitmap(size: target, appearance: appearance) { _ in action })
        let arc = try #require(action.subviews.compactMap { $0 as? ProgressArcView }.first)
        let placement = arc.frame
        let spoken = action.accessibilityValue() as? String
        let busyGlyph = action.imagePosition
        action.showActivity(nil)

        // Assert
        #expect(waiting.pixelsWide == 56 && waiting.pixelsHigh == 56)
        #expect(placement == CGRect(x: 6, y: 6, width: 16, height: 16) && !arc.animates)
        #expect(busyGlyph == .noImage && spoken == "Finding your location…")
        #expect(!action.subviews.contains { $0 === arc } && action.imagePosition == .imageOnly)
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
        let standardViewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 164.8, available: 400)
        list.place(width: 320, bandHeight: 43 + viewport, fields: 20)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsHigh == 330)
        #expect(list.frame == CGRect(x: 0, y: 36, width: 320, height: 32))
        #expect(list.choices.frame.height == 754)
        #expect(standardViewport == 164)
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
        let hasImage = reply.thumbnail.layer?.contents != nil
        let spoken = reply.accessibilityLabel()
        reply.show(glyph: nil, title: title, quote: "Waiting for message", thumbnail: nil)

        // Assert
        #expect(photo == CGRect(x: 37, y: 9.5, width: 28, height: 28))
        #expect(hasImage)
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
        let edge = choice.layer?.borderWidth
        choice.isEnabled = false

        // Assert
        #expect(idle.pixelsHigh == 64 && focused.pixelsHigh == 64)
        #expect(idleEdge == 0 && edge == 1 && choice.layer?.borderWidth == 0)
    }

    /// An empty and a filled poll choice have the same line centre as their Remove target.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pollChoiceCentresTheNativeTextAndPlaceholder(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let choice = ComposerPollChoiceField(fill: .lightGray, focusInk: .blue)
        choice.font = .systemFont(ofSize: 13)
        choice.placeholderString = "Choice 1"
        let size = CGSize(width: 160, height: 32)

        // Act
        let empty = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })
        let placeholder = choice.lineFrame
        choice.stringValue = "Wednesday"
        choice.showsFocus = true
        let filled = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })

        // Assert
        #expect(empty.pixelsHigh == 64 && filled.pixelsHigh == 64)
        #expect(placeholder == choice.lineFrame)
        #expect(placeholder.midY == 16 && (14...21).contains(placeholder.height))
    }


    /// A waiting video keeps its fallback and drops its duration until a frame arrives.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func videoChipShowsTheDurationOnlyWithItsPoster(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let remove = ComposerIconAction(image: nil, ink: .white, label: "Remove", tooltip: nil)
        let style = ComposerAttachmentChipStyle(
            colours: (.white, .black, .gray, .black), ink: (.black, .darkGray, .white), fonts: (font, font, font), glyphs: (nil, nil, nil))
        let chip = ComposerAttachmentChip(
            name: "demo", detail: "Video", spoken: "Video", visual: true, video: true, image: nil, remove: remove, style: style)
        let side: CGFloat = 60
        let size = CGSize(width: side, height: side)
        let poster = NSImage(size: size)

        // Act
        chip.showDuration("1:32")
        let waiting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in chip })
        let before = (chip.showsGlyph, chip.showsLength)
        chip.showImage(poster)
        let delivered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in chip })
        let after = (chip.showsGlyph, chip.showsLength)

        // Assert
        #expect(waiting.pixelsWide == 120 && delivered.pixelsHigh == 120)
        #expect(before.0 && !before.1 && !after.0 && after.1)
        #expect(chip.lengthBadge.frame.origin.x == 4 && chip.lengthBadge.frame.height == 16)
        #expect(chip.remove.frame == CGRect(x: 46, y: -6, width: 20, height: 20))
        #expect(chip.accessibilityLabel() == "Video")
    }

    /// Eleven 32 pt tabs keep the last target and its underline reachable in a 344 pt picker.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func packStripRevealsTheEntireSelectedTab(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let scroll = ComposerPackTabs()
        let buttons = (0..<11).map { index in NSButton(title: "Pack \(index)", target: nil, action: nil) }
        let underline = NSView()
        let host = NSView()
        for button in buttons {
            scroll.strip.addSubview(button)
        }
        scroll.strip.addSubview(underline)
        host.addSubview(scroll)
        let last = try #require(buttons.last)

        // Act
        scroll.place(in: 344, tabs: buttons, active: last, underline: underline)
        _ = try #require(ComponentGallery.bitmap(size: CGSize(width: 344, height: 32), appearance: appearance) { _ in host })
        let visible = scroll.documentVisibleRect

        // Assert
        #expect(scroll.frame == CGRect(x: 12, y: 0, width: 320, height: 32))
        #expect(scroll.strip.bounds.width == 352)
        #expect(last.frame == CGRect(x: 320, y: 0, width: 32, height: 30))
        #expect(visible.minX <= last.frame.minX && visible.maxX >= last.frame.maxX)
        #expect(underline.frame == CGRect(x: 324, y: 30, width: 24, height: 2))
    }

    /// Hover highlights a pointer target while leaving the keyboard-selected row's own plate alone.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func completionPointerPlateLeavesTheKeyboardChoiceIdentifiable(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let plate = ComposerCompletionPlate()
        let size = CGSize(width: 320, height: 32)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.addSubview(plate)
        plate.frame = host.bounds

        // Act
        plate.show(InteractionState(isHovered: true), ink: .blue, duration: 0)
        let hover = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        plate.show(InteractionState(isHovered: true, selection: .key), ink: .blue, duration: 0)
        let selected = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        #expect(try #require(hover.colorAt(x: 635, y: 32)).alphaComponent == 1)
        #expect(try #require(selected.colorAt(x: 635, y: 32)).alphaComponent == 0)
    }


    /// A keyboard focus ring and a pointer hover fill produce different pixels inside the same emoji cell.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func emojiFocusAndHoverStayDistinct(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 37, height: 33)
        let keyboard = EmojiCellSample(state: InteractionState(isFocused: true))
        let hovered = EmojiCellSample(state: InteractionState(isHovered: true))
        let pressed = EmojiCellSample(state: InteractionState(isHovered: true, isPressed: true))

        // Act
        let focus = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in keyboard })
        let hover = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in hovered })
        let press = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pressed })
        let focusMiddle = try #require(focus.colorAt(x: 37, y: 33))
        let focusTop = try #require(focus.colorAt(x: 37, y: 2))
        let hoverMiddle = try #require(hover.colorAt(x: 37, y: 33)?.usingColorSpace(.sRGB))
        let pressMiddle = try #require(press.colorAt(x: 37, y: 33)?.usingColorSpace(.sRGB))

        // Assert
        #expect(focusMiddle.alphaComponent == 0 && focusTop.alphaComponent == 1)
        #expect(hoverMiddle.redComponent > 0.8 && hoverMiddle.alphaComponent == 1)
        #expect(pressMiddle.greenComponent > 0.8 && pressMiddle.alphaComponent == 1)
    }

    /// Progress changes retain the value column and the pill's height through the finishing state.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func uploadPillDoesNotMoveWhenProgressReachesFinishing(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let pill = ComposerUploadProgress(captionFont: font, valueFont: font, ink: .white, fill: .blue, finishing: "Finishing", complete: "100%")
        pill.show(caption: "Uploading notes.txt", value: "2%")
        let width = pill.width(limit: 320)
        let size = CGSize(width: width, height: 28)

        // Act
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pill })
        let column = pill.percentage.frame
        pill.show(caption: "Uploading notes.txt", value: "Finishing")
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pill })

        // Assert
        #expect(pill.percentage.frame == column && width == pill.width(limit: 320))
        #expect(column.height == 20 && column.maxX == width - 16)
        #expect(pill.accessibilityValue() as? String == "Finishing")
    }

    /// As recipients wrap, the input keeps the 32 pt chip pitch and a complete native text line.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func newMessageRecipientEntryKeepsTheEditorAfterTheChips(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let input = NSTextField(string: "R")
        let host = NewMessageOverlayView(frame: CGRect(x: 0, y: 0, width: 160, height: 100))
        host.addSubview(input)
        host.passesThrough = { $0.y > 70 }

        // Act
        let fit = PeopleTokenLayout.arrange(chipWidths: [100, 90], editorTextWidth: 10, in: 160)
        input.frame = fit.field
        let rendered = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(rendered.pixelsWide == 320)
        #expect(fit.chips == [CGRect(x: 0, y: 0, width: 100, height: 32), CGRect(x: 0, y: 34, width: 90, height: 32)])
        #expect(input.frame == CGRect(x: 0, y: 74, width: 160, height: 20))
        #expect(fit.height == 100 && PeopleTokenLayout.lines(for: fit.height) == 3)
        #expect(host.hitTest(NSPoint(x: 40, y: 80)) == nil)
    }

    /// A narrow warning keeps its first line in the band and offers the full recovery text.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func longNoticeStaysInsideItsBandAndKeepsTheRecoveryText(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let message = "Fabric couldn't save this message on this Mac, so it wasn't sent. Free some space and press Return again."
        let notice = ComposerNoticeBand(kind: .validation, inset: 13, image: nil, font: .systemFont(ofSize: 13)) {
            ComposerNoticeBand.Look(fill: .white, rule: .gray, glyph: .orange, text: .black)
        }
        notice.show(message)
        let width: CGFloat = 144
        let lines = notice.lines(forWidth: width)
        let height = ComposerNoticeBand.height(lines: lines)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        notice.frame = host.bounds
        host.addSubview(notice)

        // Act
        let rendered = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(lines == 2 && rendered.pixelsHigh == 104)
        #expect(notice.bounds.contains(notice.sentence.frame))
        #expect(notice.sentence.frame.minY < notice.glyph.frame.midY && notice.glyph.frame.midY < notice.sentence.frame.midY)
        #expect(notice.sentence.toolTip == message)
    }

    /// Decorations and indivisible mention glyphs have ink inside their measured bounds.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func documentMarksAndMentionKeepTheirMeasuredShape(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let label = "Ava Chen"
        let size = CGSize(width: 120, height: 40)
        let marks = ComposerDocumentMarkSample(frame: CGRect(origin: .zero, size: size))
        let glyph = ComposerMentionGlyph.render(label, font: font, ink: .white, fill: .blue)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in marks })
        let quote = try #require(image.colorAt(x: 13, y: 40))
        let code = try #require(image.colorAt(x: 65, y: 40))
        let inline = try #require(image.colorAt(x: 135, y: 40))
        let markerPixels = (186..<226).contains { x in
            (10..<70).contains { y in image.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0 }
        }

        // Assert
        #expect(quote.alphaComponent == 1 && code.alphaComponent == 1 && inline.alphaComponent == 1)
        #expect(markerPixels)
        #expect(glyph.image.size == glyph.bounds.size)
        #expect(glyph.bounds.width == (label as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 10)
        #expect(glyph.bounds.minY == font.descender - 1)
    }

    /// A wrapped C58 disclosure keeps its entire explanation under the completion's row.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func completionRowAndDisclosureKeepTheirFullContent(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let message = "Custom emoji aren't encrypted, so your server can see them."
        let font = NSFont.systemFont(ofSize: 11.5)
        let emoji = CompactListRowView.emoji("👋", font: .systemFont(ofSize: 20))
        let row = CompactListRowView(variant: .completion, leading: emoji)
        let footer = ComposerCompletionFooter(image: nil, font: font, ink: .labelColor, divider: { .separatorColor })
        let narrow: CGFloat = 144
        let wide: CGFloat = 320
        let rowHeight = CompactListRowVariant.completion.height
        let height = ComposerCompletionFooter.height(of: message, width: narrow, font: font)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: narrow, height: rowHeight + height))
        row.frame = CGRect(x: 0, y: height, width: narrow, height: rowHeight)
        footer.frame = CGRect(x: 0, y: 0, width: narrow, height: height)
        host.addSubview(row)
        host.addSubview(footer)

        // Act
        row.title.stringValue = ":wave:"
        row.detail.isHidden = true
        footer.show(message)
        let shown = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })
        footer.show(nil)

        // Assert
        #expect(shown.pixelsWide == 288 && !emoji.isHidden)
        #expect(emoji.frame.width == 28 && row.title.frame.minX == 44)
        #expect(height > ComposerCompletionFooter.height(of: message, width: wide, font: font))
        #expect(footer.bounds.contains(footer.label.frame) && footer.isHidden)
    }

    /// An unresolved recipient provides its explanation and the same 20 pt Remove target as a resolved recipient.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func recipientChipKeepsItsSeparateMenuAndRemoveActions(appearance: ComponentGalleryAppearance, unknown: Bool) throws {
        // Arrange
        var menus = 0
        var removals = 0
        let help = unknown ? "No one with this ID" : nil
        let view = RecipientTokenView(
            title: "Ava Chen", spokenName: "Ava Chen", help: help, font: .systemFont(ofSize: 18), ink: .labelColor,
            leading: nil, flushLeading: false, removeImage: nil, removeLabel: "Remove"
        ) { (unknown ? nil : .blue, unknown ? .gray : nil) }
        let size = CGSize(width: 124, height: 32)
        view.onClick = { menus += 1 }
        view.onRemove = { removals += 1 }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        view.updateLayer()
        let menu = view.accessibilityPerformPress()
        let remove = view.removeButton.accessibilityPerformPress()

        // Assert
        #expect(bitmap.pixelsHigh == 64)
        #expect(view.layer?.cornerRadius == 4 && view.layer?.borderWidth == (unknown ? 1 : 0))
        #expect(view.removeButton.intrinsicContentSize == CGSize(width: 20, height: 20))
        #expect(view.accessibilityHelp() == help && menu && remove && menus == 1 && removals == 1)
    }

    /// The people panel meets the field and retains space for a directory failure and retry.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func recipientPanelKeepsTheFullWidthOfItsRows(appearance: ComponentGalleryAppearance, failed: Bool) throws {
        // Arrange
        let panel = RecipientSuggestionsSurface(palette: { (.windowBackgroundColor, .separatorColor) }) { _ in (.black, 18, 6) }
        let person = CompactListRowView(variant: .recipient)
        person.title.stringValue = "Ava Chen"
        panel.column.addArrangedSubview(person)
        person.widthAnchor.constraint(equalTo: panel.column.widthAnchor).isActive = true
        person.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let status = NSTextField(labelWithString: "The directory could not be read. Try Again")
        if failed {
            panel.column.addArrangedSubview(status)
        }
        let size = CGSize(width: 360, height: failed ? 80 : 56)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in panel })
        panel.updateLayer()
        let insets = panel.alignmentRectInsets

        // Assert
        #expect(bitmap.pixelsWide == 720)
        #expect(insets.top == 8 && insets.left == 12 && insets.bottom == 0 && insets.right == 12)
        #expect(panel.layer?.shadowRadius == 9 && panel.layer?.shadowOpacity == 1)
        #expect(panel.column.arrangedSubviews.count == (failed ? 2 : 1))
        #expect(person.frame.height == 32)
    }

    /// The live recipient editor stays in place when the room form drops its outside focus halo.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func recipientFieldFocusKeepsTheEditorFrame(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let input = NSTextField(string: "Ava")
        let field = RecipientFieldChrome(
            input: input, minimumHeight: 45.5, palette: { ($0 ? .lightGray : .white, $0 ? .blue : .gray) }, haloInk: { .blue })
        let size = CGSize(width: 160, height: 54)

        // Act
        field.showsHalo = true
        let focused = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let inputFrame = input.frame
        field.showsHalo = false
        let resting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })

        // Assert
        #expect(input.frame == inputFrame && input.stringValue == "Ava")
        #expect(try #require(focused.colorAt(x: 3, y: 54)).alphaComponent > 0)
        #expect(try #require(resting.colorAt(x: 3, y: 54)).alphaComponent == 0)
    }

    /// The smallest sticker pane keeps both grid rows, the search and the scrollable disclosure visible.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func stickerCardFitsAndReservesTwoRowsWhenDisclosureOpens(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let anchor = CGRect(x: 260, y: 44, width: 28, height: 24)
        let pane = CGRect(x: 0, y: 0, width: 320, height: 448)
        let placed = ComposerStickerPlacement.frame(size: CGSize(width: 344, height: 640), anchor: anchor, pane: pane)
        let card = ComposerPickerCard(size: placed.size, shadow: NSShadow()) { .purple }

        // Act
        let frames = ComposerStickerFrames(size: placed.size, hasAvatar: true, hasSource: true, disclosureHeight: 28, detailHeight: 160, detailOpen: true)
        let image = try #require(ComponentGallery.bitmap(size: placed.size, appearance: appearance) { _ in card })

        // Assert
        #expect(placed.width == 288 && placed.maxY == 440)
        #expect(image.pixelsWide == 576)
        #expect(ComposerStickerPlacement.columns(for: frames.grid.width) == 3)
        #expect(frames.grid.height == 152 && frames.searchBox.minY == 38)
        #expect(frames.disclosure.maxY == frames.explanation.minY && frames.explanation.height > 0)
        #expect(frames.explanation.maxY == card.bounds.maxY && frames.document.height == 160)
    }

    /// The emoji chooser fits the search, category underline and six native tone actions.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func emojiChooserKeepsTheGridAndTheToneTargets(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 376, height: 420)
        let toggle = ActionButtonView(frame: .zero)
        let font = NSFont.systemFont(ofSize: 13)
        let view = NSView()
        view.addSubview(toggle)

        // Act
        ComposerPickerText.showTone("✋", glyphFont: font, title: "Skin Tone", titleFont: font, ink: .labelColor, in: toggle)
        let frames = ComposerEmojiFrames(
            size: size, stripHeight: 41, footerHeight: 52, underline: 2, categories: 8, selected: 7, toneWidth: 90, tones: 6)
        toggle.frame = frames.tone
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })

        // Assert
        #expect(image.pixelsWide == 752 && toggle.accessibilityLabel() == "Skin Tone")
        #expect(frames.tabs.last?.minX == frames.activeTab.minX && frames.activeTab.height == 2)
        #expect(frames.searchBox.height == 36 && frames.grid.minY == frames.searchBox.maxY + 10 && frames.grid.maxY == frames.footer.minY)
        #expect(frames.toneChoices.count == 6 && frames.toneChoices.allSatisfy { $0.width == 34 && $0.height == 36 })
    }

    /// A saved pack and its unavailable counterpart reserve the same row and keep Remove separate.
    @Test(arguments: ComponentGalleryAppearance.allCases, ["Weekend", "Unavailable Pack"])
    func managedPackOffersRemoveWithoutClippingItsIdentity(appearance: ComponentGalleryAppearance, title: String) throws {
        // Arrange
        let size = CGSize(width: 380, height: 44)
        let host = NSView()
        let picture = NSImageView()
        let name = NSTextField(labelWithString: title)
        let source = NSTextField(labelWithString: "!weekend:example.org")
        let remove = ComposerPackManagement.action("Remove")
        [picture, name, source, remove].forEach(host.addSubview)

        // Act
        ComposerPackManagement.place(in: CGRect(origin: .zero, size: size), images: [picture], name: name, source: source, remove: remove)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsWide == 760 && picture.frame == CGRect(x: 0, y: 8, width: 28, height: 28))
        #expect(name.frame.minX == 40 && source.frame.maxX == remove.frame.minX - 8)
        #expect(remove.frame.maxX == size.width && remove.keyEquivalent.isEmpty)
    }

    /// An inline error stays below the draft in short and wrapped states.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func inlineFailureFitsBelowItsDraft(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let notice = ComposerInlineNotice(image: nil, glyphInk: .orange, font: .systemFont(ofSize: 13), ink: .labelColor)
        let host = ComposerTopDownView()
        notice.install(in: host)
        let size = CGSize(width: 160, height: 150)
        let message = "Fabric couldn't save this edit. Free some space and press Save again."
        let box: CGFloat = 100

        // Act
        let quiet = notice.height(for: "", width: size.width)
        let short = notice.height(for: "Try again.", width: size.width)
        let wrapped = notice.height(for: message, width: size.width)
        notice.sentence.stringValue = message
        notice.place(below: box, width: size.width, height: wrapped)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        #expect(quiet == 0 && short == 26 && wrapped == 44)
        #expect(bitmap.pixelsWide == 320 && notice.sentence.frame.minY == box + 8)
        #expect(notice.glyph.frame.minY == notice.sentence.frame.minY + 1)
        #expect(notice.sentence.toolTip == message)
    }

    /// The room glyph and Return hint use separate accessory text with the native editor's line pitch.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func accessoryTextUsesTheEditorsLineAndKeepsKeyEmphasis(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let bold = NSFont.boldSystemFont(ofSize: 13)
        let label = ComposerPlaceholderLabel.overlay()
        let hint = ComposerAccessoryText.hintLabel()
        let backdrop = NSView()
        backdrop.addSubview(label)
        backdrop.addSubview(hint)

        // Act
        let placeholder = ComposerAccessoryText.placeholder(
            lead: "Message", name: "weekend", suffix: "(not encrypted)", mark: .number, font: font, ink: .gray, baseline: 3)
        let keys = ComposerAccessoryText.hint("Return to send", font: font, ink: .labelColor, emphasis: bold, ranges: [NSRange(location: 0, length: 6)])
        label.attributedStringValue = placeholder
        hint.attributedStringValue = keys
        label.place(over: CGRect(x: 13, y: 24, width: 240, height: 22))
        hint.frame = CGRect(x: 13, y: 0, width: 240, height: 16)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 264, height: 56), appearance: appearance) { _ in backdrop })

        // Assert
        #expect(bitmap.pixelsHigh == 112 && placeholder.string == "Message #weekend (not encrypted)")
        #expect(label.frame.height == 22)
        let emphasized = keys.attributedSubstring(from: NSRange(location: 0, length: 6))
        let plain = keys.attributedSubstring(from: NSRange(location: 7, length: 7))
        #expect(emphasized.isEqual(to: ComposerAccessoryText.plain("Return", font: bold, ink: .labelColor)))
        #expect(plain.isEqual(to: ComposerAccessoryText.plain("to send", font: font, ink: .labelColor)) && !hint.isAccessibilityElement())
    }

    /// The native editor stays on TextKit 2 in the empty and typed gallery states.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nativeComposerKeepsOneTextSystem(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let system = ComposerNativeEditor.textSystem()
        let view = NSTextView(frame: system.frame, textContainer: system.container)
        let size = CGSize(width: 260, height: 60)
        var spellingCalls = 0

        // Act
        ComposerNativeEditor.configure(view, typingAttributes: [.font: NSFont.systemFont(ofSize: 15)]) { spellingCalls += 1 }
        let empty = view.string
        view.insertText("Keep the draft", replacementRange: NSRange(location: 0, length: 0))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })

        // Assert
        #expect(empty.isEmpty && bitmap.pixelsWide == 520)
        #expect(view.textContentStorage === system.storage && view.textLayoutManager != nil)
        #expect(view.string == "Keep the draft" && spellingCalls == 1)
        #expect(system.container.widthTracksTextView && system.container.lineFragmentPadding == 0 && view.allowsUndo)
    }

}

/// Draws the native quote, block, inline-code and list-marker parts at distinct sample points.
@MainActor
private final class ComposerDocumentMarkSample: NSView {
    /// Uses the same marks as the TextKit host.
    override func draw(_ dirtyRect: NSRect) {
        ComposerDocumentMark.quote(in: CGRect(x: 5, y: 5, width: 3, height: 30), ink: .purple)
        ComposerDocumentMark.codeBlock(in: CGRect(x: 18, y: 5, width: 30, height: 30), fill: .gray, edge: .black)
        ComposerDocumentMark.inlineCode(in: CGRect(x: 55, y: 10, width: 25, height: 20), fill: .blue, edge: .black)
        ComposerDocumentMark.marker("1.", in: CGRect(x: 93, y: 5, width: 20, height: 30), font: .systemFont(ofSize: 13), ink: .labelColor)
    }
}

/// Draws the production emoji cell on a transparent sample without joining a window.
@MainActor
private final class EmojiCellSample: NSView {
    /// The pointer or keyboard treatment under test.
    private let state: InteractionState

    /// Supplies one cell state to the renderer.
    init(state: InteractionState) {
        self.state = state
        super.init(frame: .zero)
    }

    /// The gallery builds samples in code.
    required init?(coder: NSCoder) { nil }

    /// Pins the pixels to the shared cell paint.
    override func draw(_ dirtyRect: NSRect) {
        ComposerEmojiCell.draw(NSAttributedString(string: ""), in: bounds, state: state, hoverInk: .red, pressInk: .green, focusInk: .blue)
    }
}
