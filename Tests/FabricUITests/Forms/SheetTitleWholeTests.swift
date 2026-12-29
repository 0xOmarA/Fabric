import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// A question whose title runs past two lines shows the whole sentence (V1N-11, V1N-15): the title takes the lines it
/// needs and the sheet grows, never cutting the sentence mid-way with no ellipsis.
@MainActor
struct SheetTitleWholeTests {
    @Test func aLongConfirmationKeepsItsFinalItemAndCancelButtonReachable() throws {
        let recipients = (1...25).map { $0 < 4 ? "@guest.\($0).regional.printing.and.delivery.office:publications.example.org" : "@guest.\($0):example.org" }
        let prompt = PromptSheet(question: PromptQuestion(
            title: "Create a private room?", detail: "This sends your message and invites 25 people.", confirm: "Create and Send",
            cancel: "Cancel", defaultButton: .cancel, recipients: recipients))
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 480), styleMask: .titled, backing: .buffered, defer: true)
        parent.isReleasedWhenClosed = false
        let window = prompt.window
        defer { window.close(); parent.close() }
        window.centeredSize = window.frame.size
        window.beginCentered(on: parent, orderFront: false)
        window.layoutIfNeeded()
        let label = try #require(prompt.detailLabel)
        let scroll = try #require(prompt.sheet?.body.arrangedSubviews.compactMap { $0 as? AppKitFormViewport }.first)
        let rows = scroll.rows.compactMap { $0 as? NSTextField }
        #expect(label.enclosingScrollView == nil)
        #expect(parent.frame.contains(window.frame))
        #expect(rows.map(\.stringValue) == recipients)
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        let document = try #require(scroll.documentView)
        func face(_ item: NSTextField) -> NSRect {
            item.convert(item.alignmentRect(forFrame: item.bounds), to: document)
        }
        let visible = scroll.documentVisibleRect
        #expect(visible.contains(face(first)) && !visible.intersects(face(last)))
        #expect(rows.allSatisfy { !visible.intersects(face($0)) || visible.contains(face($0)) })
        let cancel = try #require(prompt.cancelButton)
        #expect(window.makeFirstResponder(cancel))
        func press(_ key: NSEvent.SpecialKey, code: UInt16) throws {
            let character = String(try #require(UnicodeScalar(key.rawValue)))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        try press(.pageDown, code: 121)
        #expect(scroll.documentVisibleRect.minY > 0)
        try press(.pageUp, code: 116)
        #expect(scroll.documentVisibleRect == visible)
        try press(.end, code: 119)
        let atEnd = scroll.documentVisibleRect
        #expect(atEnd.contains(face(last)))
        #expect(rows.allSatisfy { !atEnd.intersects(face($0)) || atEnd.contains(face($0)) })
        try press(.home, code: 115)
        #expect(scroll.documentVisibleRect.contains(face(first)))
        #expect(window.firstResponder === cancel)
        for button in prompt.buttons {
            #expect(prompt.view.bounds.contains(button.convert(button.bounds, to: prompt.view)))
        }
        #expect(prompt.cancelButton?.keyEquivalent == "\r")
    }

    /// The verify and look-up questions' titles, at the prompt's width, are drawn in full.
    @Test(arguments: [
        "Verifying @maker:example.org starts a direct chat with them and sends a verification request.",
        "This link points to a conversation on chat.example.org that you are not in. Look it up?",
    ])
    func aLongTitleIsShownWhole(title: String) throws {
        let prompt = PromptSheet(question: PromptQuestion(title: title, detail: "", confirm: "Continue", cancel: "Cancel"))
        let window = SheetPointerTests.laidOut(prompt.window)
        defer { window.close() }
        let sheet = try #require(prompt.sheet)
        let label = sheet.titleLabel

        let needed = label.attributedStringValue.boundingRect(
            with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height.rounded(.up)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: label.font ?? .systemFont(ofSize: 22))
        let lines = Int((label.frame.height / lineHeight).rounded())

        #expect(label.frame.height + 0.5 >= needed, "title \(label.frame.height) pt tall needs \(needed) pt")
        #expect(lines >= 3, "\(lines) lines")
        #expect(label.stringValue == title)
    }
}
