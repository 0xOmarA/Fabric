import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The renders of health and status (DESIGN.md 3.20, [S20]) in the production main window over the design corpus: the
/// tier-3 card in the conversation card's status slot, the footer lines at the foot of the list pane and the locked
/// account's two views, each fact injected through the process's own health board and restriction board, light and
/// dark, with the window's audits beside the renders.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HealthRenders {
    /// The conversations the window lists, design-review shown.
    nonisolated static let parts: [CorpusPart] = [.designReview(.files), .row(.aliceDirect), .row(.announcements), .row(.spaces)]

    /// The server's reason a restriction quotes.
    static let reason = "Your account is under review after several spam reports."

    /// With row 19's pinned usage-limit notice: the notice's card (warning, the monthly-users sentence, Contact
    /// Administrator… and Show Notice, no close); then a suspension with the notifications line, which puts the
    /// suspension's card up and the notice and the notifications under it as tier-2 lines; then the account locked
    /// with its reason while the right card is open, which draws the locked list and page, no card, no header and no
    /// right card (closed, and not opened again by Show Details), and keeps the health lines; then the lock lifted, which
    /// shows the list pane's and the pane's views exactly as they were before the lock (an idle status label or an
    /// empty composer notice stays hidden).
    @Test func healthRendersTheNoticeTheSuspensionAndTheLock() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "health")

        // Act
        let recipe = CorpusRecipe(parts: Self.parts + [.row(.health)], entering: false, skipping: [.catchUp])
        let run = try await DesignScene.run(seeding: recipe) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            let window = try #require(scene.composition.window)
            let process = try #require(scene.composition.process)
            let key = session.surface.key
            let health = window.windowHealth
            var outputs: [RenderOutput] = []
            var cards: [HealthCard?] = []
            var lines: [[String]] = []
            try await scene.settle("the notice's card") { health.card.card != nil }
            cards.append(health.card.card)
            lines.append(health.footer.lines.map(\.text))
            outputs += try await Self.renders("notice", in: scene, into: folder)

            process.restrictions.apply(.restricted(key, .suspended, reason: UserText(Self.reason)))
            await process.environment.board.report(.problem(.loginItemNeedsApproval), from: .poster, account: key)
            await scene.advance(by: DeliveryNoticeHold.settle)
            try await scene.settle("the suspension's card") { health.card.card?.fact == .health(.session(.restricted(.suspended))) && health.footer.lines.count == 2 }
            cards.append(health.card.card)
            lines.append(health.footer.lines.map(\.text))
            outputs += try await Self.renders("suspended-with-lines", in: scene, into: folder)

            let space = try #require(manifest.rooms[.fabricDesign])
            let spaces = try #require(window.session?.rail)
            try await scene.settle("the spaces in the rail") { spaces.displayed.contains { $0.id == space } }
            await scene.operate("health.chooseSpace") {
                spaces.click(space)
            }
            let shownBefore = Self.shown(in: window)
            await scene.operate("health.rightCard") {
                window.split.showRightCard(true)
            }
            let rightCardBefore = window.split.isRightCardShown
            process.restrictions.apply(.restricted(key, .locked, reason: UserText(Self.reason)))
            try await scene.settle("the locked views") { window.lockedSlots.state == .locked }
            cards.append(health.card.card)
            lines.append(health.footer.lines.map(\.text))
            let rightCardLocked = window.split.isRightCardShown
            let lockedSpace = spaces.tiles.first { $0.kind == .space(space) }.map { (ring: $0.isChosen, alpha: $0.alphaValue) }
            outputs += try await Self.renders("locked", in: scene, into: folder)
            _ = try DesignAudits.write(outputs, surface: "s20-health", context: .other, into: folder)

            process.restrictions.apply(.lifted(key))
            try await scene.settle("the lock lifted") { window.lockedSlots.state == .active }
            let shownAfter = Self.shown(in: window)
            return HealthRun(
                outputs: outputs, cards: cards, lines: lines,
                lock: LockRun(
                    rightCard: [rightCardBefore, rightCardLocked], shownBefore: shownBefore, shownAfter: shownAfter,
                    lockedSpaceRing: lockedSpace?.ring, lockedSpaceAlpha: lockedSpace?.alpha))
        }

        // Assert
        #expect(run.value.outputs.count == 6)
        #expect(run.value.cards.map { $0?.title } == ["Message from example.org", "Your account is suspended", nil])
        #expect(run.value.cards.first??.buttons.map(BannerCopy.label(of:)) == ["Contact Administrator…", "Show Notice"])
        let notify = "Fabric can't notify you while it's closed"
        #expect(run.value.lines == [[], ["Message from example.org", notify], [notify]])
        #expect(run.value.lock?.rightCard == [true, false])
        #expect(run.value.lock?.lockedSpaceRing == false && run.value.lock?.lockedSpaceAlpha == RailView.lockedAlpha)
        #expect(run.value.lock.map { $0.shownAfter == $0.shownBefore } == true)
        #expect(run.value.lock?.shownBefore.contains(false) == true && run.value.lock?.shownBefore.contains(true) == true)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
    }

    /// Without a notice: the resource limit's card with a `mailto:` contact and its close button; then with a contact
    /// shown as text while the sync engine's retry waits (no close); then the footer with two lines, with three ("2
    /// more…") and the migration line at 42 percent.
    @Test func healthRendersTheResourceLimitAndTheFooter() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "health")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            let window = try #require(scene.composition.window)
            let process = try #require(scene.composition.process)
            let key = session.surface.key
            let health = window.windowHealth
            let board = process.environment.board
            var outputs: [RenderOutput] = []
            var cards: [HealthCard?] = []

            let mailto = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Monthly active user limit exceeded"))
            await board.report(.problem(.resourceLimited(mailto, retry: .awaitingUser)), from: .requests, account: key)
            await scene.advance(by: DeliveryNoticeHold.settle)
            try await scene.settle("the resource limit's card") { health.card.card?.dismissible == true }
            cards.append(health.card.card)
            outputs += try await Self.renders("resource-limit", in: scene, into: folder)

            let text = ResourceLimit(adminContact: UserText("Priya in #ops"), message: nil)
            await board.report(.problem(.resourceLimited(text, retry: .syncRetrying)), from: .requests, account: key)
            await scene.advance(by: DeliveryNoticeHold.minimumShown)
            try await scene.settle("the resource limit's card without a close button") { health.card.card?.dismissible == false }
            cards.append(health.card.card)
            outputs += try await Self.renders("resource-limit-text-contact", in: scene, into: folder)

            await board.report(.clear, from: .requests, account: key)
            await scene.advance(by: DeliveryNoticeHold.minimumShown)
            try await scene.settle("no card") { health.card.card == nil }
            let wording = HealthWording(user: session.surface.account.userId)
            let footers: [(String, [HealthLine])] = [
                ("footer-two", [HealthLine.of(.delivery(.loginItemNeedsApproval), wording: wording), HealthLine.of(.offline, wording: wording)]),
                (
                    "footer-three",
                    [
                        HealthLine.of(.session(.restricted(.suspended)), wording: wording), HealthLine.of(.delivery(.syncStalled), wording: wording),
                        HealthLine.of(.offline, wording: wording),
                    ]
                ),
                ("footer-migration", [HealthLine.migration(fraction: 0.42)]),
            ]
            for (state, lines) in footers {
                await scene.operate("health.footer") {
                    health.footer.show(lines)
                }
                outputs += try await Self.renders(state, in: scene, into: folder)
            }
            _ = try DesignAudits.write(outputs, surface: "s20-limit-footer", context: .other, into: folder)
            return HealthRun(outputs: outputs, cards: cards, lines: [health.footer.lines.map(\.text)])
        }

        // Assert
        #expect(run.value.outputs.count == 10)
        #expect(run.value.cards.map { $0?.buttons.count } == [1, 0])
        #expect(run.value.cards.last??.quotes == ["Administrator: Priya in #ops"])
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
    }

    /// The quit dialog [S30] in Slack's confirm anatomy (`states/046`) with one reason (its sentence, Slack's "Don't ask
    /// again" checkbox, its fix, Cancel and Quit Anyway) and with two (a row per reason), each the dialog's own window
    /// rendered light and dark at the size it lays itself out at: no system alert view or app icon, the title in 22 pt
    /// Bold, the dialog's fill `cardBackground` (white in light, dark in dark), and Quit Anyway in Slack's red as the
    /// default. One reason's render is written beside Slack's confirm dialog (`states/046`).
    @Test func quitAlertRendersOneAndSeveralReasons() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "health")
        let loginItem = QuitConcern(account: try AccountKey(String(repeating: "1", count: 32)), name: "@noor:example.org", state: .onlyWhileOpen(.loginItemNeedsApproval))
        let agent = QuitConcern(
            account: try AccountKey(String(repeating: "2", count: 32)), name: "@noor:example.org", state: .onlyWhileOpen(.agentNotRunning(.noLiveAgent)))
        let cases: [(String, [QuitConcern])] = [("quit-one-reason", [loginItem]), ("quit-two-reasons", [loginItem, agent])]

        // Act
        var outputs: [RenderOutput] = []
        var buttons: [[String]] = []
        for (state, concerns) in cases {
            let model = try #require(await QuitSheetModel.prepare(concerns: concerns, suppression: NothingSilenced()))
            let quit = QuitAlert(model: model)
            let window = quit.window
            buttons.append(quit.buttons.map(\.title))
            for appearance in RenderSet.a.appearances {
                window.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
                window.contentView?.layoutSubtreeIfNeeded()
                window.setContentSize(quit.preferredContentSize)
                window.contentView?.layoutSubtreeIfNeeded()
                let size = DesignSize(width: Int(window.frame.width.rounded()), height: Int(window.frame.height.rounded()))
                let key = try RenderKey(surface: "s30", state: state, appearance: appearance, size: size)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                outputs.append(output)
                if state == "quit-one-reason", appearance == .light {
                    _ = try CallReplica.sideBySide(output, reference: "states/046-confirm-delete-message-light.png")
                }
            }
        }

        // Assert
        #expect(buttons == [["Open Login Items…", "Cancel", "Quit Anyway"], ["Cancel", "Quit Anyway"]])
        #expect(outputs.count == 4)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(!output.sidecar.views.contains { $0.className.contains("NSAlert") }, "\(output.png.lastPathComponent) draws a system alert")
            let pixels = output.criticPixels
            let margin = pixels.colour(x: pixels.width / 2, y: pixels.height - 8 * pixels.scale)
            #expect(margin?.alpha == 1, "\(output.png.lastPathComponent): the margin under the buttons is not opaque")
            let luminance = margin?.relativeLuminance ?? .nan
            #expect(output.sidecar.render.appearance == .dark ? luminance < 0.15 : luminance > 0.6, "\(output.png.lastPathComponent): luminance \(luminance)")
        }
    }

    /// The window's questions and messages [S30] as Slack's own confirm dialogs (`states/046`, `states/051`, `states/058`),
    /// never the system's alert: Leave this room? (Cancel and Slack's green Leave), Remove this guest account? (its
    /// checkbox and line, Cancel and Slack's red Remove), a message with one green OK, and New Message (its field, Cancel
    /// and Start Chat), each the sheet's own window rendered light and dark at the size it lays itself out at. Every word
    /// is drawn with ink in Lato, no run is in the system font, and no `NSAlert` view is drawn. Remove's render is written
    /// beside Slack's archive confirm (`states/051`), the message's beside Slack's OK alert (`states/058`).
    @Test func promptSheetsRenderAsSlacksConfirmDialogs() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "health")
        let field = FormTextBox(placeholder: AppCopy.newMessagePlaceholder)
        let cases: [(state: String, sheet: PromptSheet, reference: String?)] = [
            ("prompt-leave", PromptSheet(question: PromptQuestion(title: AppCopy.leaveQuestion, detail: AppCopy.leaveDetail, confirm: AppCopy.leaveConfirm, cancel: AppCopy.cancel)), nil),
            (
                "prompt-remove-guest",
                PromptSheet(
                    question: PromptQuestion(
                        title: AppCopy.removeGuestQuestion.message, detail: AppCopy.removeGuestQuestion.detail, confirm: AppCopy.removeGuestQuestion.confirmTitle,
                        cancel: AppCopy.cancel, destructive: true),
                    option: PromptOption(title: AppCopy.leaveConversationsOption.title, line: AppCopy.leaveConversationsOption.line, isOn: true)),
                "states/051-confirm-archive-channel-light.png"
            ),
            ("prompt-inform", PromptSheet(message: "That link doesn't lead to anything Fabric can open.", ok: AppCopy.ok), "states/058-alert-limit-reached-ok-light.png"),
            (
                "prompt-new-message",
                PromptSheet(
                    question: PromptQuestion(title: AppCopy.newMessageQuestion, detail: AppCopy.newMessageDetail, confirm: AppCopy.newMessageConfirm, cancel: AppCopy.cancel),
                    field: field),
                nil
            ),
        ]

        // Act
        var outputs: [RenderOutput] = []
        var words: [[String]] = []
        for entry in cases {
            let window = entry.sheet.window
            _ = entry.sheet.view
            words.append([entry.sheet.sheet?.titleLabel.stringValue ?? ""] + [entry.sheet.detailLabel?.stringValue].compactMap { $0 } + entry.sheet.buttons.map(\.title))
            for appearance in RenderSet.a.appearances {
                window.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
                window.contentView?.layoutSubtreeIfNeeded()
                window.setContentSize(entry.sheet.preferredContentSize)
                window.contentView?.layoutSubtreeIfNeeded()
                let size = DesignSize(width: Int(window.frame.width.rounded()), height: Int(window.frame.height.rounded()))
                let key = try RenderKey(surface: "s30", state: entry.state, appearance: appearance, size: size)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                outputs.append(output)
                if let reference = entry.reference, appearance == .light {
                    _ = try CallReplica.sideBySide(output, reference: reference)
                }
            }
        }

        // Assert
        #expect(outputs.count == 8)
        for (index, output) in outputs.enumerated() {
            let problems = CorpusSceneRenders.drawn(words[index / 2], in: output)
            #expect(problems.isEmpty, "\(output.png.lastPathComponent): \(problems)")
            #expect(!output.sidecar.views.contains { $0.className.contains("NSAlert") }, "\(output.png.lastPathComponent) draws a system alert")
            let fonts = Set(output.sidecar.views.filter { $0.visibility == .shown }.flatMap(\.textRuns).map(\.font))
            #expect(fonts.allSatisfy { $0.hasPrefix("Lato") }, "\(output.png.lastPathComponent): \(fonts)")
        }
    }

    /// Which of the list pane's and the conversation pane's own views are hidden, in subview order.
    static func shown(in window: MainWindowController) -> [Bool] {
        (window.sidebar.body.subviews + window.pane.body.subviews).map(\.isHidden)
    }

    /// The window rendered light and dark as `state` of [S20].
    static func renders(_ state: String, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s20", state: state, appearance: appearance)
            outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
        }
        return outputs
    }
}

/// A suppression store that silenced nothing and remembers nothing.
private struct NothingSilenced: QuitPromptSuppression {
    /// Nothing is silenced.
    func suppressedCodes() async -> Set<String> {
        []
    }

    /// Remembers nothing.
    func suppress(_ codes: Set<String>) async {}
}

/// What a health run produced.
struct HealthRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The card at each step.
    let cards: [HealthCard?]
    /// The footer's sentences at each step.
    let lines: [[String]]
    /// The lock's and the unlock's facts, for the run that locks.
    var lock: LockRun? = nil
}

/// What locking and lifting the lock did to the window.
struct LockRun {
    /// Whether the right card showed before the lock and while locked.
    let rightCard: [Bool]
    /// Which of the list pane's and the pane's views were hidden before the lock.
    let shownBefore: [Bool]
    /// And after it lifted.
    let shownAfter: [Bool]
    /// Whether the chosen space's tile kept its ring while locked.
    let lockedSpaceRing: Bool?
    /// The chosen space's tile's opacity while locked.
    let lockedSpaceAlpha: CGFloat?
}
