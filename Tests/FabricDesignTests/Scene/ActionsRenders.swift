import AppKit
import FabricAPI
import FabricJSON
import FabricComponents
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Message actions, reactions, replies and threads (DESIGN.md 3.9, C49 to C54) rendered over the design corpus through
/// `DesignScene`: design-review around its thread root with the reaction pills and the replies bar; the hover bar over a
/// hovered message, its emoji the account's recent emoji (row 11's `m.recent_emoji`); the reactions list View Reactions
/// opens on that message, everyone who reacted under each emoji (C-50); the thread card open beside the
/// conversation, its root tinted with its bar; and the live end with the rich reply's context and quote, then with Ben
/// typing and then three people typing over the message box (C-120); each in light and dark.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActionsRenders {
    /// The corpus parts the renders seed: design-review's relations (the thread, the reactions, the edits and the rich
    /// reply) and row 11's account data, whose `m.recent_emoji` the hover bar's emoji come from.
    nonisolated static let parts: [CorpusPart] = [.designReview(.relations), .row(.accountData)]

    /// Why? on a message this Mac cannot read, as its popover draws it (C-50: no render showed it), light and dark: the
    /// sentence for a message sent before this Mac signed in, with Restore from Recovery Key where the account keeps its
    /// keys, and for a key that has not arrived on an unverified Mac of an account without key storage, with its fix; each
    /// on the card's own fill, as the popover draws it.
    /// Mistake: an empty sentence, or the two causes worded alike.
    @Test func whyPopoverRendersEachFix() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "actions-why")
        let cases: [(String, UndecryptableReason, UndecryptableRemedies)] = [
            ("why-restore", .sentBeforeThisDevice, UndecryptableRemedies(thisMac: .verified, keyStorage: true)),
            ("why-not-received", .keyNotYetReceived, UndecryptableRemedies(thisMac: .unverified, keyStorage: false, noKeyStorage: true)),
        ]

        // Act
        let run = try await DesignScene.run { scene in
            var outputs: [RenderOutput] = []
            var sentences: [String] = []
            for (state, reason, remedies) in cases {
                let why = UnreadableWhy(
                    sentence: UndecryptableText.sentence(of: reason, remedies: remedies), fixes: UndecryptableText.fixes(of: reason, remedies: remedies))
                sentences.append(why.sentence)
                let content = UnreadableWhyController(why) { _ in }
                content.view.layoutSubtreeIfNeeded()
                let fitted = content.preferredContentSize == .zero ? content.view.fittingSize : content.preferredContentSize
                let host = NSWindow(contentRect: NSRect(origin: .zero, size: fitted), styleMask: [.borderless], backing: .buffered, defer: true)
                host.isReleasedWhenClosed = false
                host.contentViewController = content
                for appearance in RenderSet.a.appearances {
                    await scene.operate("why.appearance") {
                        host.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
                        content.view.wantsLayer = true
                        content.view.layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: DesignAppearance(content.view.effectiveAppearance)).color.cgColor
                        host.contentView?.layoutSubtreeIfNeeded()
                    }
                    let key = try RenderKey(
                        surface: "s8", state: state, appearance: appearance,
                        size: DesignSize(width: Int(fitted.width.rounded()), height: Int(fitted.height.rounded())))
                    outputs.append(try await scene.render(RenderRequest(key: key), of: host, into: folder))
                }
                host.close()
            }
            return (outputs, sentences)
        }

        // Assert
        let (outputs, sentences) = run.value
        #expect(outputs.count == 4)
        #expect(sentences.allSatisfy { !$0.isEmpty } && Set(sentences).count == 2, "\(sentences)")
    }

    /// The conversation around the thread root, then the hover bar over the message with reactions, then the thread card
    /// open, light and dark: the pills, the replies bar and the hover bar's cells are drawn where the renders show them,
    /// and the thread card's timeline shows the root and its four replies. The hover bar's sidecar shows the first three
    /// of the account's stored `m.recent_emoji` (not Slack's defaults), a separator's room after them, then Add Reaction,
    /// Reply in Thread, Forward, Reply and More, and its glass in a glass host (GlassAudit reports nothing of it); the
    /// thread card's sidecar shows the open root's 3 pt bar at its row's leading edge in `threadRootBar`.
    @Test func actionsRenderReactionsRepliesHoverBarAndThreadCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "actions")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let room = try #require(manifest.rooms[.designReview])
            let root = try #require(Self.threadRoot(in: manifest))
            let reacted = try #require(Self.reactedMessage(in: manifest))
            await scene.show(room, at: .around(root), in: session)
            let window = try #require(scene.composition.window)
            let stored = try await session.surface.readers.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot).recent }.value
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "reactions-and-replies", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                try await scene.settle("the conversation's rows") { TimelineItem.contains(row: .item(.event(reacted)), in: window.timeline.displayed) }
                await scene.operate("scene.hover") {
                    Self.row(of: reacted, in: window.timeline)?.setHovering(true)
                }
                try await scene.settle("the hover bar") { !window.timeline.hoverBar.isHidden }
                let key = try RenderKey(surface: "s8", state: "hover-bar", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            await scene.operate("scene.unhover") {
                Self.row(of: reacted, in: window.timeline)?.setHovering(false)
            }
            var shownList: ReactionsListController?
            window.timeline.presentReactions = { list, _ in shownList = list }
            let reactedItem = try #require(TimelineItem.row(.item(.event(reacted)), in: window.timeline.displayed))
            await scene.operate("scene.viewReactions") { window.timeline.perform(.viewReactions, on: reactedItem) }
            try await scene.settle("the reactions list read") { (shownList?.rows.count ?? 0) >= 2 }
            let list = try #require(shownList)
            let listSize = list.preferredContentSize
            let host = NSWindow(contentRect: NSRect(origin: .zero, size: listSize), styleMask: [.borderless], backing: .buffered, defer: true)
            host.isReleasedWhenClosed = false
            host.contentViewController = list
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(
                    surface: "s8", state: "reactions-list", appearance: appearance,
                    size: DesignSize(width: Int(listSize.width.rounded()), height: Int(listSize.height.rounded())))
                outputs.append(try await scene.render(RenderRequest(key: key), of: host, into: folder))
            }
            host.close()
            window.timeline.presentReactions = nil
            for person in [CorpusPerson.ava, .ben, .maya] {
                try await corpus.receipt(of: person, reading: reacted, in: room)
            }
            let model = try #require(window.timeline.model)
            try await scene.settle("the three readers in the model") { (await model.readerOrder(of: reacted, excluding: nil))?.count ?? 0 >= 3 }
            var shownSheet: SeenBySheetController?
            window.timeline.showsSeenBy = { sheet in shownSheet = sheet }
            await scene.operate("scene.seenBy") { window.timeline.showSeenBy(reacted, excluding: nil) }
            try await scene.settle("the Seen by sheet's readers") { (shownSheet?.readers.count ?? 0) >= 3 }
            let sheet = try #require(shownSheet)
            let sheetSize = sheet.view.fittingSize
            let sheetHost = NSWindow(contentRect: NSRect(origin: .zero, size: sheetSize), styleMask: [.borderless], backing: .buffered, defer: true)
            sheetHost.isReleasedWhenClosed = false
            sheetHost.contentViewController = sheet
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(
                    surface: "s8", state: "seen-by-sheet", appearance: appearance,
                    size: DesignSize(width: Int(sheetSize.width.rounded()), height: Int(sheetSize.height.rounded())))
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetHost, into: folder))
            }
            sheetHost.close()
            window.timeline.dismissSeenBy(sheet)
            window.timeline.showsSeenBy = nil
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") {
                window.openThread(root, in: timelineKey)
            }
            try await scene.settle("the thread card's root and replies") {
                TimelineItem.contains(row: .item(.event(root)), in: window.threadCard.timeline.displayed) && window.threadCard.timeline.displayed.count >= 5
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s9", state: "thread-card", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let threadRows = window.threadCard.timeline.displayed.count
            await scene.operate("scene.closeThread") {
                window.closeThread()
            }
            await scene.show(room, at: .liveEnd, in: session)
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "rich-reply", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let typingLine = window.pane.composerSurface.typingLine
            for (people, state) in [([CorpusPerson.ben], "typing-one"), ([.ben, .maya, .priya], "typing-several")] {
                for person in people {
                    try await corpus.call(
                        person, .put, "rooms/\(DesignCorpus.segment(room.rawValue))/typing/\(DesignCorpus.segment(person.userID))",
                        body: ["typing": true, "timeout": 60000])
                }
                try await scene.settle("\(people.count) people typing") {
                    guard !typingLine.isHidden, let words = typingLine.text else { return false }
                    return people.count == 1 ? words.contains(CorpusPerson.ben.displayName) : !words.contains(" is typing")
                }
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s8", state: state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s9-actions", context: .other, into: folder)
            return ActionsRun(outputs: outputs, threadRows: threadRows, storedRecentEmoji: stored)
        }

        // Assert
        #expect(run.value.outputs.count == 16)
        #expect(run.value.threadRows >= 5)
        let stored = run.value.storedRecentEmoji
        #expect(stored.count >= 3, "row 11 stores \(stored)")
        let oneClick = Array(RecentReactions.list(of: stored).prefix(3))
        #expect(oneClick == Array(stored.prefix(3)).map(ReactionKey.outgoing), "\(oneClick)")
        for output in run.value.outputs {
            let sidecar = output.sidecar
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            let parts = Set(sidecar.views.filter { $0.visibility == .shown }.compactMap(\.part))
            #expect(parts.contains(.repliesBar) || sidecar.render.state != "reactions-and-replies", "\(sidecar.render)")
            if sidecar.render.state == "hover-bar" {
                #expect(parts.contains(.hoverBar), "\(sidecar.render)")
                // One-click reactions are off until Settings turns them on, as Slack ships them.
                Self.expectHoverBar(in: sidecar, emoji: [])
            }
            if sidecar.render.state == "thread-card" {
                Self.expectThreadRootBar(in: sidecar)
            }
        }
    }

    /// The hover bar of `sidecar` (C51): `emoji` first, then Slack's five action cells, the separator's 9 pt after the
    /// emoji, and one glass shape that names the `floating-controls` host, of which GlassAudit reports nothing.
    static func expectHoverBar(in sidecar: RenderSidecar, emoji: [String]) {
        let cells = MessageActionsSidecar.hoverCells(in: sidecar)
        let bar = MessageActionsSidecar.hoverBar(in: sidecar)
        let glass = MessageActionsSidecar.hoverGlass(in: sidecar)
        #expect(MessageActionsSidecar.hoverEmoji(in: sidecar) == emoji, "\(sidecar.render)")
        #expect(cells.count == emoji.count + 5, "\(sidecar.render)")
        let separator = emoji.isEmpty ? 0 : TimelineHoverBar.separatorSpace * 2 + 1
        #expect(bar?.frame.width == Double(TimelineHoverBar.inset * 2 + CGFloat(cells.count) * TimelineHoverBar.cellSide + separator), "\(sidecar.render)")
        #expect(glass.count == 1, "\(sidecar.render)")
        #expect(glass.allSatisfy { sidecar.nearestRegion(of: $0)?.region == .floatingControls }, "\(sidecar.render)")
        #expect(MessageActionsSidecar.hoverGlassFindings(in: sidecar).isEmpty, "\(MessageActionsSidecar.hoverGlassFindings(in: sidecar))")
    }

    /// The open thread root of `sidecar` (C40, G19): one 3 pt bar the row's height at its row's leading edge, in
    /// `threadRootBar` resolved in the render's appearance.
    static func expectThreadRootBar(in sidecar: RenderSidecar) {
        let bars = MessageActionsSidecar.threadRootBars(in: sidecar)
        #expect(bars.count == 1, "\(sidecar.render)")
        let appearance: FabricUI.DesignAppearance = sidecar.render.appearance == .dark ? .dark : .light
        let expected = ColourPalettes.srgb(FabricColor.resolved(.threadRootBar, in: appearance))
        for (bar, row) in bars {
            #expect(row?.className.hasSuffix("TimelineRowView") == true, "\(String(describing: row?.className))")
            #expect(bar.frame.width == 3 && bar.frame.x == row?.frame.x && bar.frame.height == row?.frame.height, "\(bar.frame)")
            #expect(bar.colours.contains { $0.slot == .background && $0.colour == expected }, "\(bar.colours) \(expected)")
        }
    }

    /// The design-review thread root the corpus expects.
    static func threadRoot(in manifest: CorpusManifest) -> EventId? {
        for expectation in manifest.expectations[.designReview] ?? [] {
            if case .thread(let root, _) = expectation {
                return root
            }
        }
        return nil
    }

    /// The design-review message the corpus expects reactions on.
    static func reactedMessage(in manifest: CorpusManifest) -> EventId? {
        for expectation in manifest.expectations[.designReview] ?? [] {
            if case .reactions(let event, _) = expectation {
                return event
            }
        }
        return nil
    }

    /// The row view of `event` in `timeline`, when its row is on screen.
    static func row(of event: EventId, in timeline: TimelineViewController) -> TimelineRowView? {
        guard let index = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed) else {
            return nil
        }
        timeline.table.scrollRowToVisible(index)
        return timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
    }
}

/// What the actions run produced.
struct ActionsRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The rows the thread card's timeline showed.
    let threadRows: Int
    /// The account's `m.recent_emoji` as the store held it, most recent first.
    let storedRecentEmoji: [String]
}

