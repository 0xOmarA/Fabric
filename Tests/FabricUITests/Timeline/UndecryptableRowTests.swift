import AppKit
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRichText
import FabricCrypto
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// A message this Mac cannot decrypt shows DESIGN 3.8.3's two row forms (the owner's report of 2026-11-17: "Asking your
/// other devices for this message's key…" on every screenful of history read as something wrong): while its key may
/// still come, "Waiting for this message…" and nothing else; otherwise "Unable to decrypt · " and a short reason, with
/// Why? where the full sentence says more, and the one fix only inside it. Messages from before this Mac say so once per
/// conversation, under the newest of them, with the fix the account has.
@MainActor
struct UndecryptableRowTests {
    /// The reasons under which something under way can still bring the key: the session's first request awaits its answer
    /// (EI reads it over each reason it is asked for, and only for the first request), the key backup is read, the channel
    /// to the sender's device is repaired. Once those ran out the row says why (the lead's decision: waiting ends).
    static let waiting: [UndecryptableReason] = [
        .askingOtherDevices(.sentBeforeThisDevice), .askingOtherDevices(.keyNotYetReceived), .askingOtherDevices(.ratchetedPastIndex(firstKnown: MessageIndex(4))),
        .awaitingBackup, .olmChannelBroken,
    ]

    /// Every other reason, with the line its row draws and whether it draws Why?.
    static let unable: [(reason: UndecryptableReason, line: String, why: Bool)] = [
        (.keyNotYetReceived, "Unable to decrypt · Key not received", true),
        (.sentBeforeThisDevice, "Unable to decrypt · Sent before this Mac", false),
        (.sentBeforeJoin, "Unable to decrypt · Sent before you joined", true),
        (.withheld(.historyNotShared), "Unable to decrypt · Sent before you joined", true),
        (.withheld(.unverified), "Unable to decrypt · This Mac isn't verified", true),
        (.withheld(.blacklisted), "Unable to decrypt · Sender didn't share it", true),
        (.withheld(.unauthorised), "Unable to decrypt · Sender didn't share it", true),
        (.withheld(.unavailable), "Unable to decrypt · Sender didn't share it", true),
        (.withheld(.noOlm), "Unable to decrypt · Sender didn't share it", true),
        (.withheld(.unknown("org.example.other")), "Unable to decrypt · Sender didn't share it", true),
        (.backupCopyUnusable(.decryptionFailed), "Unable to decrypt · Backup copy can't be used", true),
        (.ratchetedPastIndex(firstKnown: MessageIndex(4)), "Unable to decrypt · Only later messages", true),
        (.duplicateIndex, "Unable to decrypt · Damaged", true),
        (.invalid(.badMac), "Unable to decrypt · Damaged", true),
        (.unsupportedAlgorithm(.unknown("org.example.algorithm")), "Unable to decrypt · Not supported", true),
        (.unknown, "Unable to decrypt", false),
    ]

    /// The row of an undecryptable event `id` for `reason`.
    static func row(_ reason: UndecryptableReason, id: String = "utd") throws -> TimelineItem {
        let event = try EventId("$\(id):example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return TimelineItem(id: .item(.event(event)), content: .undecryptable(header, reason))
    }

    /// A row context of the main timeline, with `remedies` and the history line `historyKeys`.
    static func context(_ remedies: UndecryptableRemedies, historyKeys: HistoryKeysLine? = nil) -> TimelineRowContext {
        TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"), remedies: remedies,
            historyKeys: historyKeys)
    }

    /// An unverified Mac of an account with key storage: every remedy there is.
    static let everyRemedy = UndecryptableRemedies(thisMac: .unverified, keyStorage: true)

    /// The body lines `item` draws with `context`: every line but the name row's.
    static func bodyLines(of item: TimelineItem, context: TimelineRowContext) -> [String] {
        TimelineRowLines.drawing(for: item, width: 900, height: 120, context: context, reveal: .resting).lines.map(\.text).filter { $0 != "Bob" && $0 != "09:00" }
    }

    /// Whether `drawing` draws the undecryptable shield.
    static func drawsShield(_ drawing: RowDrawing) -> Bool {
        drawing.marks.contains { mark in
            if case .symbol(.xmarkShield, _, _, _) = mark.shape {
                return true
            }
            return false
        }
    }

    /// The owner's case: a message from before this Mac whose key his other device is asked for (and every other key that
    /// may still come) draws "Waiting for this message…" and nothing else, with every remedy the account could have: no
    /// word of asking devices, no recovery key, no shield, no link. VoiceOver and the reply quote say the same.
    @Test func aMessageWhoseKeyMayStillComeOnlyWaits() throws {
        // Arrange
        let context = Self.context(Self.everyRemedy)

        for reason in Self.waiting {
            // Act
            let item = try Self.row(reason)
            let drawing = TimelineRowLines.drawing(for: item, width: 900, height: 80, context: context, reveal: .resting)
            let lines = Self.bodyLines(of: item, context: context)
            let description = TimelineRowDescription(item: item, context: context)
            let quote = TimelineText.summary(of: item.content, context: context)

            // Assert
            #expect(lines == ["Waiting for this message…"], "\(reason)")
            #expect(drawing.inlineAction == nil, "\(reason)")
            #expect(!Self.drawsShield(drawing), "\(reason)")
            #expect(description.label.contains("Waiting for this message"), "\(reason)")
            #expect(!description.label.contains("Asking") && !description.label.contains("recovery key"), "\(reason): \(description.label)")
            #expect(quote == "Waiting for this message", "\(reason)")
            #expect(description.actions == [.copyLink, .viewSource], "\(reason)")
        }
    }

    /// Every other reason draws the shield, "Unable to decrypt · " and its short reason, and Why? where the sentence says
    /// more; a message from before this Mac and a reason Fabric cannot establish draw no link.
    @Test func everyOtherReasonSaysUnableWithItsShortReason() throws {
        // Arrange
        let context = Self.context(Self.everyRemedy)

        for (reason, line, why) in Self.unable {
            // Act
            let item = try Self.row(reason)
            let drawing = TimelineRowLines.drawing(for: item, width: 900, height: 80, context: context, reveal: .resting)
            let actions = TimelineRowDescription(item: item, context: context).actions

            // Assert
            #expect(Self.bodyLines(of: item, context: context) == [line], "\(reason)")
            #expect(Self.drawsShield(drawing), "\(reason)")
            #expect((drawing.inlineAction?.action == .explainUnreadable) == why, "\(reason)")
            #expect(drawing.inlineAction == nil || drawing.inlineAction?.title == "Why?", "\(reason)")
            #expect(actions.contains(.explainUnreadable) == why, "\(reason)")
        }
    }

    /// Why? holds the full sentence and only a fix the account has: the recovery key with key storage, verifying this Mac
    /// only while it is not verified, nothing where neither helps or the key does not depend on the person.
    @Test func whyShowsTheFullSentenceAndOnlyAFixTheAccountHas() throws {
        // Arrange
        let storage = Self.context(UndecryptableRemedies(thisMac: .verified, keyStorage: true))
        let unverified = Self.context(UndecryptableRemedies(thisMac: .unverified, keyStorage: false))
        let neither = Self.context(UndecryptableRemedies(thisMac: .verified, keyStorage: false))

        // Act
        let notReceived = UnreadableWhy(try Self.row(.keyNotYetReceived), context: storage)
        let laterOnly = UnreadableWhy(try Self.row(.ratchetedPastIndex(firstKnown: MessageIndex(4))), context: storage)
        let laterOnlyBare = UnreadableWhy(try Self.row(.ratchetedPastIndex(firstKnown: MessageIndex(4))), context: neither)
        let refused = UnreadableWhy(try Self.row(.withheld(.unverified)), context: unverified)
        let refusedVerified = UnreadableWhy(try Self.row(.withheld(.unverified)), context: neither)

        // Assert
        let notReceivedBare = UnreadableWhy(try Self.row(.keyNotYetReceived), context: neither)
        let notReceivedUnverified = UnreadableWhy(try Self.row(.keyNotYetReceived), context: unverified)
        #expect(notReceived?.fix == .restoreFromRecoveryKey)
        #expect(notReceivedUnverified?.fix == .verifyThisMac)
        #expect(
            notReceivedBare
                == UnreadableWhy(
                    sentence:
                        "This Mac hasn't received this message's key. If the sender's device or one of your devices sends it later, the message appears here.",
                    fixes: []))
        #expect(laterOnly?.fix == .restoreFromRecoveryKey)
        #expect(laterOnly?.fix?.title == "Restore from Recovery Key…")
        #expect(laterOnlyBare?.fix == nil)
        #expect(refused?.fix == .verifyThisMac)
        #expect(refused?.fix?.title == "Verify This Mac…")
        #expect(refused?.sentence == "The sender's device didn't share this message because this Mac isn't verified.")
        #expect(refusedVerified?.fix == nil)
    }

    /// The conversation says once, under the newest unreadable message from before this Mac (asked for or not), what may
    /// bring those keys, with the one fix: the backup with key storage, verification on an unverified Mac without it,
    /// nothing where neither helps. The row grows by the line, and only that row draws it.
    @Test func theHistoryLineSitsUnderTheNewestMessageFromBeforeThisMac() throws {
        // Arrange
        let older = try Self.row(.sentBeforeThisDevice, id: "older")
        let newest = try Self.row(.askingOtherDevices(.sentBeforeThisDevice), id: "newest")
        let later = try Self.row(.keyNotYetReceived, id: "later")
        let rows = [older, newest, later]

        // Act
        let restore = HistoryKeysLine.of(rows, remedies: UndecryptableRemedies(thisMac: .verified, keyStorage: true))
        let verify = HistoryKeysLine.of(rows, remedies: UndecryptableRemedies(thisMac: .unverified, keyStorage: false))
        let none = HistoryKeysLine.of(rows, remedies: UndecryptableRemedies(thisMac: .verified, keyStorage: false))
        let without = HistoryKeysLine.of([later], remedies: Self.everyRemedy)
        let context = Self.context(Self.everyRemedy, historyKeys: restore)
        let drawing = TimelineRowLines.drawing(for: newest, width: 900, height: 120, context: context, reveal: .resting)
        let olderLines = Self.bodyLines(of: older, context: context)
        let tall = TimelineRowMetrics.height(of: newest, textHeight: 0, textWidth: 800, historyKeys: restore)
        let short = TimelineRowMetrics.height(of: newest, textHeight: 0, textWidth: 800)

        // Assert
        #expect(restore == HistoryKeysLine(row: newest.id, fix: .restoreFromRecoveryKey))
        #expect(restore?.words == "Your key backup may have the keys for messages from before you signed in on this Mac.")
        #expect(verify == HistoryKeysLine(row: newest.id, fix: .verifyThisMac))
        #expect(verify?.words == "Verify this Mac to read messages from before you signed in on it.")
        #expect(none == nil)
        #expect(without == nil)
        #expect(Self.bodyLines(of: newest, context: context) == ["Waiting for this message…", "Your key backup may have the keys for messages from before you signed in on this Mac."])
        #expect(drawing.inlineAction?.action == .restoreFromRecoveryKey)
        #expect(drawing.inlineAction?.title == "Restore from Recovery Key…")
        #expect(olderLines == ["Unable to decrypt · Sent before this Mac"])
        #expect(tall == short + TimelineRowMetrics.historyKeysAbove + TimelineRowMetrics.noticeHeight)
        #expect(TimelineRowDescription(item: newest, context: context).label.contains("Your key backup may have the keys"))
    }

    /// The cell reads the history sentence and its native button draws and presses on the same baseline.
    @Test func theCentredHistoryLineKeepsItsPressableButton() throws {
        // Arrange
        let item = try Self.row(.sentBeforeThisDevice)
        let history = HistoryKeysLine(row: item.id, fix: .restoreFromRecoveryKey)
        let context = Self.context(Self.everyRemedy, historyKeys: history)
        let width: CGFloat = 900
        let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: width), historyKeys: history)
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let cell = TimelineRowCell(frame: row.bounds)
        let handler = SendingRowHandler()
        row.addSubview(cell)

        // Act
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler))
        row.layoutSubtreeIfNeeded()
        let button = try #require(row.inlineActionControl)
        let element = try #require(cell.element.accessibilityChildren()?.first as? NSButtonCell)
        let words = try #require(row.drawnLines.last)
        let baseline = try #require(words.baseline)
        let buttonBaseline = button.frame.minY + element.titleRect(forBounds: button.bounds).minY + button.firstBaselineOffsetFromTop
        _ = element.accessibilityPerformPress()

        // Assert
        #expect(cell.element.accessibilityLabel()?.contains("Unable to decrypt · Sent before this Mac, " + history.words) == true)
        #expect(element === button.cell && element.isAccessibilityElement() && element.accessibilityRole() == .button)
        #expect(element.accessibilityLabel() == "Restore from Recovery Key…" && element.accessibilityTitle() == "Restore from Recovery Key…")
        #expect(handler.performed == [.restoreFromRecoveryKey])
        #expect(!button.isTransparent && words.text == history.words)
        #expect(abs(buttonBaseline - baseline) <= 0.5)
        #expect(words.frame.midY == (TimelineRowMetrics.contentTop(of: item) + TimelineRowMetrics.noticeHeight + height) / 2)
    }

    /// An account without key storage (the owner's account: no backup line in his log) is never offered the recovery key,
    /// which would restore from nothing: the line under the newest message from before this Mac says where the keys can
    /// come from, with Import Keys…, and Why? offers Import Keys… and, on a verified Mac that can set it up, Set Up
    /// Recovery…; an unverified Mac is offered verification first. Nothing is silent.
    @Test func anAccountWithoutKeyStorageIsOfferedWhatCanBringTheKeysNeverTheRecoveryKey() throws {
        // Arrange
        let verified = UndecryptableRemedies(thisMac: .verified, keyStorage: false, noKeyStorage: true)
        let unverified = UndecryptableRemedies(thisMac: .unverified, keyStorage: false, noKeyStorage: true)
        let older = try Self.row(.sentBeforeThisDevice, id: "older")
        let newest = try Self.row(.sentBeforeThisDevice, id: "newest")
        let late = try Self.row(.keyNotYetReceived, id: "late")
        let reasons: [UndecryptableReason] = [.sentBeforeThisDevice, .keyNotYetReceived, .ratchetedPastIndex(firstKnown: MessageIndex(4)), .withheld(.unverified)]

        // Act
        let line = HistoryKeysLine.of([older, newest, late], remedies: verified)
        let drawing = TimelineRowLines.drawing(for: newest, width: 1_200, height: 160, context: Self.context(verified, historyKeys: line), reveal: .resting)
        let whyVerified = UnreadableWhy(late, context: Self.context(verified))
        let whyUnverified = UnreadableWhy(late, context: Self.context(unverified))
        let offered = reasons.flatMap { UndecryptableText.fixes(of: $0, remedies: verified) + UndecryptableText.fixes(of: $0, remedies: unverified) }

        // Assert
        #expect(line == HistoryKeysLine(row: newest.id, fix: .importKeys))
        #expect(
            line?.words
                == "These messages were sent before this Mac signed in. Your account has no key backup, so their keys can only come from one of your other devices, or from a key file exported there.")
        #expect(drawing.inlineAction?.title == "Import Keys…")
        #expect(whyVerified?.fixes == [.importKeys, .setUpRecovery])
        #expect(whyVerified?.fixes.map(\.title) == ["Import Keys…", "Set Up Recovery…"])
        #expect(whyUnverified?.fixes == [.verifyThisMac, .importKeys])
        #expect(!offered.contains(.restoreFromRecoveryKey), "an account without key storage was offered the recovery key: \(offered)")
    }

    /// At the smallest window (472 pt: the rail and a 400 pt conversation card, the list pane collapsed) the line under
    /// the newest message from before this Mac wraps at the text column and is never cut: every drawn line fits its frame,
    /// the lines read the whole sentence in order, the fix stands inside the column after the last words or on a line of
    /// its own, and the row is as tall as the lines it draws. Before, the sentence was one line, cut at the column's end.
    @Test(arguments: [UnreadableFix.restoreFromRecoveryKey, .verifyThisMac, .importKeys])
    func theHistoryLineWrapsAtTheSmallestWindowAndIsNeverCut(_ fix: UnreadableFix) throws {
        // Arrange
        let table: CGFloat = 400
        let column = TimelineRowMetrics.textWidth(inTableOf: table)
        let newest = try Self.row(.sentBeforeThisDevice, id: "newest")
        let line = HistoryKeysLine(row: newest.id, fix: fix)
        let font = RowLineStyle.secondary.font
        let context = Self.context(Self.everyRemedy, historyKeys: line)

        // Act
        let drawing = TimelineRowLines.drawing(for: newest, width: table, height: 200, context: context, reveal: .resting)
        let drawn = drawing.lines.filter { $0.style == .secondary && $0.text != "09:00" }
        let layout = TimelineRowLines.historyKeysLayout(line, width: column)
        let height = TimelineRowMetrics.height(of: newest, textHeight: 0, textWidth: column, historyKeys: line)
        let bare = TimelineRowMetrics.height(of: newest, textHeight: 0, textWidth: column)
        print("history line at \(column) pt (\(fix)): \(layout.lines.map { "“\($0)”" }.joined(separator: " / ")) + “\(fix.title)” on line \(layout.linkLine + 1)")

        // Assert
        #expect(drawn.map(\.text).joined(separator: " ") == line.words, "\(drawn.map(\.text))")
        #expect(drawn.count >= 2, "the sentence did not wrap at \(column) pt")
        for text in drawn {
            let width = ceil((text.text as NSString).size(withAttributes: [.font: font]).width)
            #expect(width <= text.frame.width + 1 && text.frame.maxX <= TimelineRowMetrics.textLeading + column + 0.5, "cut: “\(text.text)” is \(width) pt in \(text.frame)")
        }
        let link = try #require(drawing.inlineAction)
        #expect(link.title == fix.title)
        #expect(link.frame.maxX <= TimelineRowMetrics.textLeading + column + 0.5, "the fix stands outside the column: \(link.frame)")
        #expect(height == bare + TimelineRowMetrics.historyKeysAbove + CGFloat(layout.lineCount) * TimelineRowMetrics.noticeHeight)
    }

    /// Each fix is its own control, wherever it stands (the lead's decision of 2026-11-18): the line under the newest
    /// message from before this Mac carries its fix's own action, and each of Why?'s buttons hands its own fix to the
    /// row, never Encryption Settings…, which would send the person to Settings to press it again.
    @Test(arguments: [UnreadableFix.restoreFromRecoveryKey, .verifyThisMac, .importKeys])
    func eachFixIsItsOwnControlOnTheLineAndInWhy(_ fix: UnreadableFix) throws {
        // Arrange
        let newest = try Self.row(.sentBeforeThisDevice, id: "newest")
        let line = HistoryKeysLine(row: newest.id, fix: fix)
        let context = Self.context(Self.everyRemedy, historyKeys: line)
        var pressed: [UnreadableFix] = []
        let why = UnreadableWhyController(UnreadableWhy(sentence: "s", fixes: [.importKeys, .setUpRecovery])) { pressed.append($0) }

        // Act
        let drawing = TimelineRowLines.drawing(for: newest, width: 900, height: 200, context: context, reveal: .resting)
        why.press(.setUpRecovery)
        why.press(.importKeys)

        // Assert
        #expect(drawing.inlineAction?.action == fix.action)
        #expect(fix.action != .openEncryptionSettings)
        #expect(pressed == [.setUpRecovery, .importKeys])
        #expect([UnreadableFix.restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac].map(\.action) == [
            .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
        ])
    }
}
