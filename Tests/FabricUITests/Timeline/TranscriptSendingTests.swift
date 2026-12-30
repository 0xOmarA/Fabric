import AppKit
import FabricAPI
import FabricCore
import FabricProtocol
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTextLayout
import FabricUI
import FabricWork
import Foundation
import Observation
import Synchronization
import Testing

@testable import FabricPresentation

/// An unsent message's row as DESIGN 3.12 draws it: the pending look after 2 s, the failure line's inline fix, Delete
/// and glyph with the fix menu, the label VoiceOver reads, and the upload bar on the media frame; the gap row's four
/// states; the jump pills that point up (C62); and the day dividers' reader of the system's day (C45).
@MainActor
struct TranscriptSendingTests {
    /// The account.
    static let me = try! UserId("@me:fabric.test")
    /// The locale the words are checked in.
    static let locale = Locale(identifier: "en_US")

    /// The pin or thread colour remains above a jump, with hover behind both.
    @Test(arguments: [PaintRole.fixed(.pinnedTint), .fixed(.threadRootTint)])
    func jumpingToAPinKeepsItsTextReadable(overlay: PaintRole) {
        let inks: [(PaintRole, ContrastKind)] = [
            (.fixed(.bodyText), .body), (.fixed(.metaText), .text), (.fixed(.link), .text),
            (.fixed(.pinnedLabel), .text), (.theme(.jumpFlashBar), .glyph),
        ]
        for appearance in DesignAppearance.allCases {
            for (role, kind) in inks {
                let pair = ContrastPair(role, on: [overlay, .theme(.jumpFlashTint), .fixed(.messageRowHover)], base: .card, kind, role.name)
                let ratio = ContrastRules.ratio(of: pair, in: appearance)
                #expect(ratio >= kind.required(in: appearance), "\(appearance) \(role) \(ratio)")
            }
        }
    }

    /// A pending message keeps its row as it is for 2 s, then its text takes `metaText`, which keeps 4.5:1 on the card
    /// in light and dark (text at 60 percent would not); a failed one keeps `bodyText`.
    @Test func pendingRowKeepsTextContrast() throws {
        let early = try Self.echo("t1", phase: .sending, pendingLook: .notYet)
        let late = try Self.echo("t2", phase: .sending, pendingLook: .shown)
        let failed = try Self.echo("t3", phase: .failed(.noAnswer), pendingLook: .notYet)
        let pending = ContrastPair(.fixed(.metaText), base: .card, .text, "a pending message's text")

        let roles = [early, late, failed].map { Self.rowView(showing: $0).textView.textRole }
        let ratios = [DesignAppearance.light, .dark].map { ContrastRules.ratio(of: pending, in: $0) }

        #expect(roles == [.bodyText, .metaText, .bodyText])
        #expect(ratios.allSatisfy { $0 >= 4.5 })
    }

    /// Each blocked or failed row of 3.12.2 offers its inline fix and its menu: Try Again where the phase lists it
    /// (first Learn More only with an `http(s)` page, Contact Administrator… only with a `mailto:` contact), Send as File
    /// for a too-long text, nothing inline where there is no fix; then Delete Message and Copy as the table lists them.
    @Test func inlineFixFollowsTheTable() throws {
        let page = UserLimit(info: LimitInfo(text: "https://example.org/limits"), upgrade: .raisable)
        let ftp = UserLimit(info: LimitInfo(text: "ftp://example.org/limits"), upgrade: .hard)
        let mail = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: nil)
        let plain = ResourceLimit(adminContact: UserText("call Sam"), message: nil)
        let phases: [OutgoingPhase] = [
            .failed(.noAnswer), .failed(.rejected(try ErrorCode("M_FORBIDDEN"))), .failed(.userLimited(page)), .failed(.userLimited(ftp)),
            .failed(.resourceLimited(mail)), .failed(.resourceLimited(plain)), .failed(.encryptionUnsupported(algorithm: "m.megolm.v2")),
            .failed(.notJoined), .failed(.attachmentUnreadable), .blocked(.contentTooLarge(bytes: 70_000)), .blocked(.trustPolicy),
        ]

        let fixes = try phases.enumerated().map { index, phase in try #require(SendingFixes(try Self.echoItem("f\(index)", phase: phase), server: "example.org")) }

        #expect(fixes.map(\.inline) == [.tryAgain, nil, .tryAgain, .tryAgain, .tryAgain, .tryAgain, nil, nil, .tryAgain, .sendAsFile, nil])
        #expect(
            fixes.map(\.actions) == [
                [.tryAgain, .deleteUnsent, .copy], [.deleteUnsent, .copy], [.learnMore, .tryAgain, .deleteUnsent, .copy],
                [.tryAgain, .deleteUnsent, .copy], [.contactAdministrator, .tryAgain, .deleteUnsent, .copy], [.tryAgain, .deleteUnsent, .copy],
                [.deleteUnsent, .copy], [.deleteUnsent, .copy], [.tryAgain, .deleteUnsent], [.sendAsFile, .deleteUnsent, .copy], [.sendAnyway, .deleteUnsent],
            ])
        #expect(fixes[0].reasons == ["Your server didn't respond, so this message wasn't sent."])
        #expect(fixes[1].reasons == ["You are not allowed to do that here."])
        let unknown = try #require(SendingFixes(try Self.echoItem("unknown", phase: .failed(.rejected(try ErrorCode("M_UNKNOWN")))), server: "example.org"))
        #expect(unknown.inline == .tryAgain && unknown.actions.first == .tryAgain)
        let refused = try Self.echoItem("refused", phase: phases[1])
        #expect(SendingState(refused) == .failure("Not delivered · You are not allowed to do that here."))
        #expect(fixes[2].reasons.map(Self.withoutIsolates) == ["You've reached a limit on your account at example.org.", "Your server says this limit can be raised."])
        #expect(fixes[5].reasons.map(Self.withoutIsolates) == ["example.org has reached a usage limit.", "Administrator: call Sam"])
        #expect(SendingFixes(try Self.echoItem("sent", phase: .sent(try EventId("$sent"))), server: "example.org") == nil)
        #expect(SendingFixes(try Self.echoItem("queued", phase: .queued), server: "example.org") == nil)
    }

    /// A usable administrator link wins, otherwise the fix menu can open the published support contacts.
    @Test func resourceLimitOffersPublishedSupportOnlyWithoutAnAdministratorLink() throws {
        let fallback = ResourceLimit(adminContact: nil, message: nil)
        let direct = ResourceLimit(adminContact: UserText("mailto:support@example.org"), message: nil)
        let message = try Self.echoItem("usage-limit", phase: .failed(.resourceLimited(fallback)))
        let withLink = try Self.echoItem("direct-support", phase: .failed(.resourceLimited(direct)))

        let unknown = SendingFixes(message, server: "example.org")
        let published = SendingFixes(message, server: "example.org", serverSupportAvailable: true)
        let administrator = SendingFixes(withLink, server: "example.org", serverSupportAvailable: true)

        #expect(unknown?.actions == [.tryAgain, .deleteUnsent, .copy])
        #expect(published?.actions == [.contactServerSupport, .tryAgain, .deleteUnsent, .copy])
        #expect(published?.inline == .tryAgain)
        #expect(administrator?.actions == [.contactAdministrator, .tryAgain, .deleteUnsent, .copy])
    }

    /// A message the trust policy holds back offers what 3.12.2 lists for it: with the people holding it known, Review
    /// Devices… inline and first in the menu, then Send Anyway and Delete Message; while they are not known, no inline fix
    /// (Send Anyway accepts a changed identity, so it is never a one-click fix on the line) and Send Anyway and Delete
    /// Message in the menu. The items carry their names.
    @Test func heldMessageOffersReviewDevicesSendAnywayAndDelete() throws {
        var named = try Self.echoItem("held-named", phase: .blocked(.trustPolicy))
        named.heldBy = [UserText("Ava Chen")]
        let unnamed = try Self.echoItem("held-unnamed", phase: .blocked(.trustPolicy))

        let withNames = try #require(SendingFixes(named, server: "example.org"))
        let withoutNames = try #require(SendingFixes(unnamed, server: "example.org"))

        #expect(withNames.inline == .reviewDevices)
        #expect(withNames.actions == [.reviewDevices, .sendAnyway, .deleteUnsent])
        #expect(withNames.reasons.map(Self.withoutIsolates) == ["Ava Chen's identity changed, so Fabric paused this message. Make sure it's really them, then verify them again or send it anyway."])
        #expect(withoutNames.inline == nil)
        #expect(withoutNames.actions == [.sendAnyway, .deleteUnsent])
        #expect([TimelineRowAction.reviewDevices, .sendAnyway].map(\.title) == ["Review Devices…", "Send Anyway"])
    }

    /// The failure glyph sits centred in the 36 pt avatar column on the failure line's centre, under a run's first row's
    /// avatar and in a continuation's empty gutter alike; the inline fix follows the words 8 pt after them, then a quiet
    /// dot and Delete, Slack's retry and delete under a failed message.
    @Test func failureGlyphSitsInTheAvatarColumn() throws {
        var first = try Self.echo("g1", phase: .failed(.noAnswer), pendingLook: .notYet)
        first.placement = RowPlacement(run: .first, ownSender: OwnSender(user: Self.me, label: .named(UserText("Noor"))))
        var continuation = first
        continuation.placement.run = .continuation
        let context = Self.context()

        let drawings = [first, continuation].map { row in
            TimelineRowLines.drawing(for: row, width: 900, height: TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: 600), context: context, reveal: .resting)
        }

        for drawing in drawings {
            let controls = try #require(drawing.failure)
            let words = try #require(drawing.lines.first { $0.style == .failure })
            let fix = try #require(controls.fix)
            let delete = try #require(controls.delete)
            let dot = try #require(drawing.lines.first { $0.text == "·" })
            #expect(controls.glyph.midX == TimelineRowMetrics.leadingInset + TimelineRowMetrics.avatarSide / 2)
            #expect(abs(controls.glyph.midY - words.frame.midY) <= 1)
            #expect(fix.title == "Try Again" && fix.frame.minX == words.frame.maxX + 8)
            #expect(dot.frame.minX == fix.frame.maxX + 5 && delete.frame.minX == dot.frame.maxX + 5)
            #expect(delete.title == "Delete" && delete.action == .deleteUnsent)
        }
        #expect(drawings[0].avatar != nil && drawings[1].avatar == nil)
    }

    @Test func aFailedEditKeepsItsSpoilersHiddenAndOffersCopyAndDiscard() throws {
        let transaction = try TransactionId("correction")
        let echo = OutgoingEchoItem(
            transaction: transaction, kind: .edit, body: UserText("Captions private"), phase: .blocked(.contentTooLarge(bytes: 71_270)),
            queue: .failed(.gaveUp), document: RichContent.document(html: #"<p>Captions <span data-mx-spoiler>private</span></p>"#))
        let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
        let handler = SendingRowHandler()
        let view = Self.rowView(showing: row, handler: handler, width: 320)
        let label = try #require(view.accessibilityLabel())
        #expect(label.contains("Unsent edit") && label.contains("Captions") && !label.contains("private"))
        #expect(view.fixMenu?.items.prefix(2).map(\.title) == ["Copy Edited Text", "Discard Edit"])
        #expect(view.accessibilityCustomActions()?.map(\.name) == ["Copy Edited Text", "Discard Edit"])
        let copy = try #require(view.inlineFixButton)
        let discard = try #require(view.inlineDeleteButton)
        #expect(view.bounds.contains(copy.frame) && view.bounds.contains(discard.frame))
        #expect(!copy.frame.intersects(discard.frame))
        copy.performClick(nil)
        discard.performClick(nil)
        #expect(handler.performed == [.copy, .deleteUnsent] && handler.items == [row.id, row.id])
    }

    /// A send the server never answered shows "Not delivered" with the inline Try Again and Delete and the glyph button
    /// "Options"; its fix menu (the glyph and the context menu) offers Try Again, Delete Message and Copy, then the last
    /// section's delivery row, "Not delivered" with the reason under it, not clickable; the inline actions and the menu's
    /// items reach the timeline with the row, as its VoiceOver actions do.
    @Test func gaveUpSendShowsNotDeliveredWithTryAgain() throws {
        let row = try Self.echo("gave-up", phase: .failed(.noAnswer), pendingLook: .notYet)
        let handler = SendingRowHandler()
        let view = Self.rowView(showing: row, handler: handler)

        let words = view.drawnLines.first { $0.style == .failure }?.text
        let fix = view.inlineFixButton
        fix?.performClick(nil)
        let delete = view.inlineDeleteButton
        delete?.performClick(nil)
        let menu = try #require(view.fixMenu)
        let deleteItem = try #require(menu.items.firstIndex { $0.title == "Delete Message" })
        menu.performActionForItem(at: deleteItem)
        let custom = view.accessibilityCustomActions()?.map(\.name)

        #expect(words == "Not delivered")
        #expect(fix?.title == "Try Again")
        #expect(delete?.title == "Delete" && delete?.accessibilityLabel() == "Delete Message")
        #expect(view.fixOptionsButton?.accessibilityLabel() == "Options")
        #expect(view.fixOptionsButton?.accessibilityHelp() == "Shows ways to fix this message")
        #expect(menu.items.map(\.title) == ["Try Again", "Delete Message", "Copy", "", "Not delivered"])
        #expect(menu.items.last?.subtitle == "Your server didn't respond, so this message wasn't sent.")
        #expect(menu.items.last?.isEnabled == false)
        #expect(handler.performed == [.tryAgain, .deleteUnsent, .deleteUnsent])
        #expect(handler.items.allSatisfy { $0 == row.id })
        #expect(custom == ["Try Again", "Delete Message", "Copy"])
    }

    /// In a 320 pt thread a refused reply's failure line shows the server's whole reason, each of its lines drawn whole,
    /// with Delete on the line below the words and inside the row (C-113: the line read "Not delivered · You are not allow…" beside
    /// Delete).
    @Test func aNarrowThreadShowsTheWholeReasonWithDelete() throws {
        let row = try Self.echo("refused-narrow", phase: .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        let view = Self.rowView(showing: row, width: 320)

        let lines = view.drawnLines.filter { $0.style == .failure }
        let cut = lines.filter { $0.frame.width < ceil(($0.text as NSString).size(withAttributes: [.font: $0.font]).width) }
        let delete = try #require(view.inlineDeleteButton)

        #expect(lines.map(\.text).joined(separator: " ") == "Not delivered · You are not allowed to do that here.")
        #expect(cut.isEmpty, "\(cut.map(\.text))")
        #expect(delete.frame.minY > (lines.last?.frame.midY ?? .infinity), "\(lines.map(\.frame)) \(delete.frame)")
        #expect(view.bounds.contains(delete.frame), "\(view.bounds) \(delete.frame)")
    }

    /// VoiceOver hears the failure line as one element, "Not delivered, <reason>", whose one child is the Options button,
    /// the failure glyph; the inline Try Again and Delete are not elements of their own.
    @Test func failureLineIsOneElementWithOptions() throws {
        let view = Self.rowView(showing: try Self.echo("gave-up", phase: .failed(.noAnswer), pendingLook: .notYet))

        let children = view.accessibilityChildren() ?? []
        let line = try #require(view.failureLineElement)
        let lineChildren = line.accessibilityChildren() ?? []

        #expect(children.contains { ($0 as AnyObject) === line })
        #expect(!children.contains { $0 is NSButton })
        #expect(line.accessibilityLabel() == "Not delivered, Your server didn't respond, so this message wasn't sent.")
        #expect(lineChildren.count == 1)
        #expect((lineChildren.first as AnyObject?) === view.fixOptionsButton)
        #expect(view.inlineFixButton?.isAccessibilityElement() == false)
        #expect(view.inlineDeleteButton?.isAccessibilityElement() == false)
    }

    /// VoiceOver hears an echo's state at the end of its label: nothing in its first 2 s, "sending" after them, the
    /// waiting reason, the suspension's sentence, "not delivered" with the reason sentence, or "not sent" with it.
    @Test func echoLabelEndsWithItsState() throws {
        let rows = [
            try Self.echo("l1", phase: .sending, pendingLook: .notYet), try Self.echo("l2", phase: .sending, pendingLook: .shown),
            try Self.echo("l3", phase: .waiting(.keyShares), pendingLook: .shown), try Self.echo("l4", phase: .sending, queue: .parked(.accountRestricted)),
            try Self.echo("l5", phase: .failed(.noAnswer)), try Self.echo("l6", phase: .failed(.notJoined)),
        ]

        let labels = rows.map { Self.withoutIsolates(TimelineRowDescription(item: $0, context: Self.context()).label) }

        #expect(
            labels == [
                "Noor, 9:00 AM, Hi", "Noor, 9:00 AM, Hi, sending", "Noor, 9:00 AM, Hi, Waiting for encryption keys",
                "Noor, 9:00 AM, Hi, Your account is suspended. This message will be sent when fabric.test lifts the suspension.",
                "Noor, 9:00 AM, Hi, not delivered, Your server didn't respond, so this message wasn't sent.",
                "Noor, 9:00 AM, Hi, not sent, You're no longer in this conversation, so this message can't be sent.",
            ])
    }

    /// A photo uploading shows its share on the photo, not in a line under it: the 3 pt `accent` bar
    /// runs along the bottom of the photo's frame (fitted to 360 x 270 pt from its declared 1600 x 1200), as wide as 40
    /// percent of the frame inside its corners, under "Sending…" in the name's slot (`FilesCaptionTests`), with no text
    /// of its own; the bar goes once the upload ends. A file names its upload state beneath its name.
    @Test func uploadBarSitsOnTheMediaFrameOfAnyUploadingEcho() throws {
        let size = DeclaredSize.valid(try PixelSize(width: 1600, height: 1200))
        let uploading = try Self.echo("photo", phase: .uploading(done: 40, total: 100), media: .visual(size))
        let sent = try Self.echo("photo", phase: .sent(try EventId("$photo")), media: .visual(size))
        let plain = try Self.echo("plain", phase: .uploading(done: 40, total: 100))
        let file = try Self.echo("file", phase: .uploading(done: 100, total: 100), media: .file)

        let height = TimelineRowMetrics.height(of: uploading, textHeight: 18, textWidth: 600)
        let drawing = TimelineRowLines.drawing(for: uploading, width: 900, height: height, context: Self.context(), reveal: .resting)
        let afterwards = TimelineRowLines.drawing(for: sent, width: 900, height: height, context: Self.context(), reveal: .resting)
        let frame = try #require(drawing.marks.first { Self.fill($0) == .tileFill && $0.frame.height > 100 }?.frame)
        let bar = try #require(drawing.marks.first { Self.fill($0) == .accent }?.frame)
        let fileHeight = TimelineRowMetrics.height(of: file, textHeight: 18, textWidth: 600)
        let card = TimelineRowLines.drawing(for: file, width: 900, height: fileHeight, context: Self.context(), reveal: .resting)

        #expect(frame.size == CGSize(width: 360, height: 270))
        let caption = TimelineRowMetrics.fileNameAbove + TimelineRowMetrics.fileNameHeight
        #expect(height == TimelineRowMetrics.height(of: plain, textHeight: 18, textWidth: 600) - 18 + caption + TimelineRowMetrics.mediaAbove + 270)
        #expect(bar.height == 3 && bar.maxY == frame.maxY && bar.minX == frame.minX + 8)
        #expect(abs(bar.width - (frame.width - 16) * 0.4) < 0.01)
        let uploadCaption = L10n.timelineUploadingProgress(percent: 0.4.formatted(.percent.precision(.fractionLength(0))))
        #expect(drawing.lines.contains { $0.style == .fileName && $0.text == uploadCaption && frame.contains($0.frame) })
        #expect(!afterwards.marks.contains { Self.fill($0) == .accent })
        #expect(!afterwards.lines.contains { $0.text == uploadCaption })
        #expect(card.lines.contains { $0.style == .fileTitle && $0.text == "Hi" })
        #expect(card.lines.contains { $0.style == .fileName && $0.text == "Finishing…" })
        #expect(card.marks.first { Self.fill($0) == .accent && $0.frame.height == 3 }?.frame.maxY == fileHeight - TimelineRowMetrics.runBottom)
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard)
        #expect(layout.textRow(for: file, width: try LayoutWidth(points: 600)) == nil)
        #expect(layout.textRow(for: uploading, width: try LayoutWidth(points: 600)) == nil)
    }

    /// A file card's tile takes its file type's colour as Slack's does, never the system accent (which follows the
    /// user's System Settings): a PDF Slack's red, an audio clip its blue, any other file the generic file blue; the
    /// failure line's Try Again and Delete are Slack's link blue, not the accent either.
    @Test func fileTilesTakeTheirTypesColourAndFixesTakeLinkBlue() throws {
        let file = try Self.echo("file", phase: .uploading(done: 40, total: 100), media: .file)
        let failed = try Self.echo("gave-up", phase: .failed(.noAnswer), pendingLook: .notYet)

        let card = TimelineRowLines.drawing(
            for: file, width: 900, height: TimelineRowMetrics.height(of: file, textHeight: 18, textWidth: 600), context: Self.context(), reveal: .resting)
        let tiles = card.marks.filter { $0.frame.size == CGSize(width: 36, height: 36) }.compactMap(Self.fill)
        let view = Self.rowView(showing: failed, handler: SendingRowHandler())
        let fixColours = [view.inlineFixButton, view.inlineDeleteButton].map { button in
            button.flatMap { (try? AttributedString($0.attributedTitle, including: \.appKit))?.runs.first?.appKit.foregroundColor }
        }

        #expect(TimelineRowLines.fileTile(named: "header-spec.pdf", audio: false) == .fileTilePDF)
        #expect(TimelineRowLines.fileTile(named: "Notes.PDF", audio: false) == .fileTilePDF)
        #expect(TimelineRowLines.fileTile(named: "notes.txt", audio: false) == .fileTileGeneric)
        #expect(TimelineRowLines.fileTile(named: "voice-note.wav", audio: true) == .fileTileAudio)
        #expect(tiles == [.fileTileGeneric])
        #expect(fixColours == [FabricColor.color(.link), FabricColor.color(.link)])
    }

    /// The gap row's states (owner 2026-11-22: nobody is asked to load missing messages): a gap nothing failed on spins
    /// beside "Loading messages…" and offers no button, before its request starts as while it loads, since the app fills
    /// it by itself; offline says so without a button or spinner; a gap whose request failed, in this process or as
    /// stored, offers Try Again. Fails if an idle gap offered a button (the old "Load missing messages") or a failed one
    /// offered none.
    @Test func gapRowShowsItsStates() throws {
        let gap = HistoryGap.room(try GapID(7))
        let row = TimelineItem(id: .item(.gap(try GapID(7))), content: .gap(GapItem(gap: gap, fill: .idle)))
        let stored = TimelineItem(id: .item(.gap(try GapID(7))), content: .gap(GapItem(gap: gap, fill: .retrying)))
        let live = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Self.locale)
        var opening = live
        opening.deferredLoadingGap = gap
        let shownRows = [
            (row, live),
            (row, TimelineRowContext(backward: .idle, gaps: [gap: .loading(gap)], freshness: .live, names: NoMentionNames(), locale: Self.locale)),
            (row, TimelineRowContext(backward: .idle, freshness: .offline, names: NoMentionNames(), locale: Self.locale)),
            (row, TimelineRowContext(backward: .idle, gaps: [gap: .failing(gap, .connectivity)], freshness: .live, names: NoMentionNames(), locale: Self.locale)),
            (stored, live),
            (row, opening),
            (stored, opening),
        ]

        let views = shownRows.map { Self.rowView(showing: $0.0, context: $0.1) }
        let shown = views.map { view in (button: view.gapButtonTitle, line: view.drawnLines.first { $0.style == .summary }?.text, spins: view.gapSpinnerSpins) }
        let actions = shownRows.map { TimelineRowAction.available(for: $0.0, in: $0.1) }

        #expect(shown[0].button == nil && shown[0].line == "Loading messages…" && shown[0].spins)
        #expect(shown[1].button == nil && shown[1].line == "Loading messages…" && shown[1].spins)
        #expect(shown[2].button == nil && shown[2].line == "Offline" && !shown[2].spins)
        #expect(shown[3].button == "Try Again" && shown[3].line == "Couldn't load messages." && !shown[3].spins)
        #expect(shown[4].button == "Try Again" && shown[4].line == "Couldn't load messages." && !shown[4].spins)
        #expect(shown[5].button == nil && shown[5].line == nil && !shown[5].spins)
        #expect(shown[6].button == "Try Again" && shown[6].line == "Couldn't load messages." && !shown[6].spins)
        #expect(actions == [[], [], [], [.loadMissing], [.loadMissing], [], [.loadMissing]])
    }

    /// While the New line is above the visible rows, the unread pill counts the messages after it, and it goes for good
    /// once the New line was visible; the mentions pill holds the highlighted messages after the New line above the
    /// visible rows that were never visible, nearest last, and drops each one seen or jumped to.
    @Test func upPillsFollowTheNewLineAndUnseenMentions() throws {
        let alice = try UserId("@alice:fabric.test")
        var rows = [try Self.message("$0", from: alice), TimelineItem(id: .readMarker, content: .readMarker)]
        for index in 1...30 {
            rows.append(try Self.message("$\(index)", from: index % 10 == 0 ? Self.me : alice, highlighted: [3, 7, 25].contains(index)))
        }
        var tracker = JumpPillTracker()

        let atTheEnd = tracker.update(rows: rows, visible: 22..<32)
        let afterJump = { () -> AbovePills in
            tracker.see(atTheEnd.mentions.last ?? .readMarker)
            return tracker.update(rows: rows, visible: 22..<32)
        }()
        let pastTheSeven = tracker.update(rows: rows, visible: 6..<16)
        let atTheNewLine = tracker.update(rows: rows, visible: 0..<10)
        let backDown = tracker.update(rows: rows, visible: 22..<32)

        #expect(atTheEnd.unread == 27)
        #expect(atTheEnd.mentions == [.item(.event(try EventId("$3"))), .item(.event(try EventId("$7")))])
        #expect(afterJump.mentions == [.item(.event(try EventId("$3")))])
        let three = TimelineRowID.item(.event(try EventId("$3")))
        #expect(pastTheSeven.unread == 27)
        #expect(pastTheSeven.mentions == [three])
        #expect(atTheNewLine.unread == nil && atTheNewLine.mentions.isEmpty)
        #expect(backDown == .none)
    }

    /// The unread pill points up only while an unread message lies above the visible rows: with the New line just off
    /// the top but every unread message on screen it stays hidden; with one unread message above, it counts them all.
    @Test func unreadPillNeedsAnUnreadMessageAbove() throws {
        let alice = try UserId("@alice:fabric.test")
        var rows = [try Self.message("$0", from: alice), TimelineItem(id: .readMarker, content: .readMarker)]
        for index in 1...5 {
            rows.append(try Self.message("$\(index)", from: alice))
        }

        var onScreen = JumpPillTracker()
        let allVisible = onScreen.update(rows: rows, visible: 2..<7)
        var oneAbove = JumpPillTracker()
        let firstAbove = oneAbove.update(rows: rows, visible: 3..<7)

        #expect(allVisible.unread == nil)
        #expect(firstAbove.unread == 5)
    }

    /// The window's day reader reads its clock's day in its calendar, and when the system says the day changed
    /// (`NSCalendarDayChanged`) it reads it again and tells its observers, so the timeline asks for a frame: the 8th
    /// before midnight, the 9th after it, with the observer told.
    @Test func dayReaderMovesAtTheSystemsDayChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let clock = MovingEchoClock(ServerInstant(milliseconds: 1_794_182_340_000))
        let center = NotificationCenter()
        let reader = ClockTranscriptDay(clock: clock, calendar: calendar, center: center, delivery: .duringPost)
        let changed = Mutex(false)

        let evening = withObservationTracking {
            reader.today()
        } onChange: {
            changed.withLock { $0 = true }
        }
        clock.instant = ServerInstant(milliseconds: 1_794_182_460_000)
        center.post(name: .NSCalendarDayChanged, object: nil)
        let toldAtTheChange = changed.withLock { $0 }
        let nextDay = reader.today()

        #expect(evening == .known(try DayStamp(year: 2026, month: 11, day: 8)))
        #expect(toldAtTheChange)
        #expect(nextDay == .known(try DayStamp(year: 2026, month: 11, day: 9)))
    }

    /// A row view showing `item` at 900 x its height, sending to `handler`.
    static func rowView(
        showing item: TimelineItem, context: TimelineRowContext = context(), handler: any TimelineRowHandling = SendingRowHandler(), width: CGFloat = 900
    ) -> TimelineRowView {
        let height = TimelineRowMetrics.height(of: item, textHeight: 18, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let view = TimelineRowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 18, image: nil, context: context, handler: handler))
        view.layoutSubtreeIfNeeded()
        view.layout()
        return view
    }

    /// Delete is unavailable for a suspended send whose request may already have reached the server.
    @Test func suspendedSendUsesTheSameWithdrawalGateAsAnOfflineSend() throws {
        var echo = try Self.echoItem("suspended", phase: .sending, queue: .parked(.accountRestricted))
        echo.withdrawal = .tooLate

        let uncertain = SendingFixes(echo, server: "example.org")
        echo.withdrawal = .possible
        let cancellable = SendingFixes(echo, server: "example.org")

        #expect(uncertain?.actions == [.copy])
        #expect(cancellable?.actions == [.deleteUnsent, .copy])
    }

    /// The first local reply adds its divider at once. Neither a stored event still waiting for its
    /// transaction link nor a send already identified by the store counts twice.
    @Test func firstReplyAddsItsDividerAndNeverDuplicatesIt() throws {
        let root = try Self.message("$root", from: ListsStore.alice)
        let sent = try Self.echo("tx", phase: .sent(EventId("$reply")))
        let sending = try Self.echo("other", phase: .sending)
        let failed = try Self.echo("failed", phase: .failed(.noAnswer))
        let reply = try Self.message("$reply", from: Self.me)
        let one = TimelineModel.includingSends(in: root, echoes: [sent, failed], received: [])
        let two = TimelineModel.includingSends(in: one, echoes: [sent, sending], received: [reply])
        let known = one.withHeader { $0.thread = .root(replies: .approximate(atLeast: 12), participation: .yes) }
        let partial = TimelineModel.includingSends(in: known, echoes: [sending], received: [])
        #expect(TimelineRowHeader.header(of: one.content)?.thread == .root(replies: .exact(1), participation: .yes))
        #expect(TimelineRowHeader.header(of: two.content)?.thread == .root(replies: .exact(2), participation: .yes))
        #expect(TimelineRowHeader.header(of: partial.content)?.thread == .root(replies: .approximate(atLeast: 13), participation: .yes))
        #expect(TimelineModel.includingSends(in: one, echoes: [sent], received: [sent]) == one)
        #expect(TimelineModel.includingSends(in: root, echoes: [failed], received: []) == root)
    }

    /// An own echo row of transaction `id`, starting a run with the account named Noor, stamped at 9:00 AM.
    static func echo(
        _ id: String, phase: OutgoingPhase, queue: OutgoingQueueState = .waiting, pendingLook: PendingLook = .notYet, media: EchoMedia? = nil,
        writtenInOlderVersion: Bool = false
    ) throws -> TimelineItem {
        var item = try echoItem(id, phase: phase, queue: queue)
        item.writtenInOlderVersion = writtenInOlderVersion
        item.pendingLook = pendingLook
        item.media = media
        item.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(item.transaction)), content: .outgoing(item))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: me, label: .named(UserText("Noor"))))
        return row
    }

    /// An own text echo of transaction `id` in `phase`.
    static func echoItem(_ id: String, phase: OutgoingPhase, queue: OutgoingQueueState = .waiting) throws -> OutgoingEchoItem {
        OutgoingEchoItem(transaction: try TransactionId(id), kind: .message, body: UserText("Hi"), phase: phase, queue: queue)
    }

    /// A text message of `event` from `sender`, highlighted for the account when `highlighted`.
    static func message(_ event: String, from sender: UserId, highlighted: Bool = false) throws -> TimelineItem {
        let header = EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText("Alice")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none, authenticity: .notEncrypted)
        let mentions = MentionsOfYou(pills: .none, highlight: highlighted ? .highlighted : .notHighlighted)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent), reply: .none,
            mentionsOfYou: mentions)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }

    /// A row context in en_US.
    static func context() -> TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale)
    }

    /// The fill role of a mark that fills a rectangle.
    static func fill(_ mark: RowMark) -> ColourRole? {
        if case .rounded(_, let fill?, _) = mark.shape { fill } else { nil }
    }

    /// `text` without the bidirectional isolates the strings put around names.
    static func withoutIsolates(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }
}

/// A row handler that records what the row asked for.
final class SendingRowHandler: TimelineRowHandling {
    /// The actions performed, in order.
    private(set) var performed: [TimelineRowAction] = []
    /// The rows they were performed on.
    private(set) var items: [TimelineRowID] = []

    /// Records `action` on `item`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        performed.append(action)
        items.append(item.id)
    }

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A wall clock the test moves.
final class MovingEchoClock: EchoClock {
    /// The instant it reads, behind a lock, since the reader may read it from any thread.
    private let reading: Mutex<ServerInstant>

    /// A clock reading `instant`.
    init(_ instant: ServerInstant) {
        reading = Mutex(instant)
    }

    /// The instant it reads; the test sets it to move the clock.
    nonisolated var instant: ServerInstant {
        get { reading.withLock { $0 } }
        set { reading.withLock { $0 = newValue } }
    }

    nonisolated func now() -> ServerInstant {
        instant
    }

    /// Never woken in these tests: ends at once.
    func sleep(until instant: ServerInstant) async throws {
        throw CancellationError()
    }
}
