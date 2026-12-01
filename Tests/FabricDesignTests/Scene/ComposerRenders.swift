import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The composer and the bar in its place (DESIGN.md 3.11, C55, C56, C60) rendered over the design corpus through
/// `DesignScene`, light and dark: the empty composer of an encrypted conversation and of one without encryption, one
/// line typed, text that wraps into two rows, the formatting row, the reply row, Reply in Thread's row, the notice row,
/// attachment chips, the narrow card's two rows, and the invite bar in the composer's place; each render with the
/// composer's audits and the surface's critic packet.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerRenders {
    /// Design-review's composer through its states, light and dark, each reading the picture: the composer's glass is
    /// shown at the card's foot with the height its layout gives; the empty placeholder names the conversation; typed
    /// text tints Send and shows the Return hint; wrapped text, the formatting row, the reply row, the notice row and
    /// the chips take two rows. The video chip's frame and length are given as the readers give them for a real clip,
    /// since the scratch file holds no movie.
    @Test func composerRendersDesignReviewsStates() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")
        let references = ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment))
        let files = try Self.attachmentFiles()

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let window = try #require(scene.composition.window)
            var outputs: [ComposerRender] = []
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            outputs += try await Self.renderBoth("empty", in: scene, window: window, into: folder)
            await Self.type("I'll post the dark captures after lunch", in: scene, window: window)
            outputs += try await Self.renderBoth("one-line", in: scene, window: window, into: folder)
            await Self.type(" and ask Ava to review the spacing of the header capsules, the rail's tiles and the list rows before Friday.\nThen we ship.", in: scene, window: window)
            outputs += try await Self.renderBoth("two-rows", in: scene, window: window, into: folder)
            await scene.operate("scene.formatting") {
                guard let composer = window.pane.composer else {
                    return
                }
                window.pane.composerSurface.setFormattingShown(true)
                window.window?.makeFirstResponder(composer.textView)
                let bold = (composer.textView.string as NSString).range(of: "dark captures")
                composer.textView.setSelectedRange(bold)
                composer.textView.toggleComposerBold(nil)
            }
            outputs += try await Self.renderBoth("formatting", in: scene, window: window, into: folder)
            await Self.clear(in: scene, window: window)
            let replied = try #require(window.pane.timeline.displayed.last { item in
                if case .message = item.content { return true }
                return false
            })
            await scene.operate("scene.reply") {
                guard case .item(let identity) = replied.id, case .event(let event) = identity else {
                    return
                }
                window.pane.composer?.beginReply(to: event, thread: .main)
            }
            outputs += try await Self.renderBoth("reply", in: scene, window: window, into: folder)
            await scene.operate("scene.cancelReply") { window.pane.composer?.cancelReply() }
            await scene.operate("scene.replyInThread") {
                guard case .item(let identity) = replied.id, case .event(let event) = identity else {
                    return
                }
                window.pane.composer?.beginThread(root: event, rooting: .mayRoot)
            }
            outputs += try await Self.renderBoth("thread-reply", in: scene, window: window, into: folder)
            await scene.operate("scene.cancelThread") { window.pane.composer?.cancelReply() }
            await Self.type("/invite", in: scene, window: window)
            await scene.operate("scene.send") { window.pane.composer?.send() }
            try await scene.settle("the notice row") { window.pane.composer?.notice != nil }
            outputs += try await Self.renderBoth("notice", in: scene, window: window, into: folder)
            await Self.clear(in: scene, window: window)
            await scene.operate("scene.poll") { window.pane.composer?.beginPoll() }
            await Self.type("Which day works for the crit?", in: scene, window: window)
            await scene.operate("scene.pollChoices") {
                let row = window.pane.composerSurface.pollRow
                for (index, choice) in ["Tuesday", "Wednesday"].enumerated() {
                    row.fields[index].stringValue = choice
                    row.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: row.fields[index]))
                }
            }
            outputs += try await Self.renderBoth("poll-editor", in: scene, window: window, into: folder)
            await scene.operate("scene.maximumPollChoices") {
                guard let composer = window.pane.composer else { return }
                for index in 2..<20 {
                    composer.setPollChoice(index, "Option \(index + 1)")
                }
            }
            try #require(window.pane.composer?.pollDraft?.choices.count == 20)
            outputs += try await Self.renderBoth("poll-editor-maximum", in: scene, window: window, into: folder)
            outputs += try await Self.renderBoth("poll-editor-maximum", size: .small, in: scene, window: window, into: folder)
            await scene.operate("scene.cancelPoll") { window.pane.composer?.cancelPoll() }
            await Self.clear(in: scene, window: window)
            await scene.operate("scene.videoFrame") {
                let surface = window.pane.composerSurface
                let read = surface.thumbnail
                let frame = Self.videoFrame()
                surface.thumbnail = { attachment in
                    if case .file(let url) = attachment, ComposerChipContent.isVideo(url) {
                        return frame
                    }
                    return await read(attachment)
                }
                surface.videoLength = { _ in 92 }
            }
            await scene.operate("scene.attach") { window.pane.composer?.attach(files.map { .file($0) }) }
            await window.pane.composerSurface.thumbnailsSettled()
            outputs += try await Self.renderBoth("chips", in: scene, window: window, into: folder)
            await scene.operate("scene.detach") {
                while let composer = window.pane.composer, !composer.attachments.isEmpty {
                    composer.removeAttachment(at: 0)
                }
            }
            outputs += try await Self.renderBoth("narrow", size: .small, in: scene, window: window, into: folder)
            let findings = try DesignAudits.write(outputs.map(\.output), surface: "s11-composer", context: .other, into: folder)
            let packet = try CriticPacketBuilder.build(
                CriticPacketRequest(
                    surface: "s11", subjects: ["s11"], specSections: ["DESIGN.md 3.11", "DESIGN.md C44", "DESIGN.md C55", "DESIGN.md C56", "DESIGN.md C60"], run: folder,
                    references: references, repository: DesignRepository.root, findings: findings))
            return ComposerRun(renders: outputs, packet: packet)
        }

        // Assert
        let renders = run.value.renders
        #expect(renders.count == 24)
        let pollSizes = Set(renders.filter { $0.state == "poll-editor-maximum" }.map { $0.output.sidecar.render.size })
        #expect(pollSizes == [.standard, .small])
        for render in renders {
            let problems = Self.problems(of: render)
            #expect(problems.isEmpty, "\(render.output.sidecar.render): \(problems)")
        }
        let packed = Set(run.value.packet.renders.map { $0.png.lastPathComponent })
        #expect(packed.isSuperset(of: renders.map { $0.output.png.lastPathComponent }))
    }

    /// Three or twenty answers leave the question, actions and at least 96 pt of transcript in the minimum window.
    @Test func compactPollKeepsTheConversationVisible() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer-poll-compact")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let session = corpus.session
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: session)
            try await scene.settle("the conversation composer") { window.pane.composer != nil }
            await scene.operate("scene.compactPoll") {
                window.pane.composer?.beginPoll()
                window.pane.composer?.setPollChoice(0, "Tuesday")
                window.pane.composer?.setPollChoice(1, "Wednesday")
            }
            await Self.type("Which day works for the crit?", in: scene, window: window)
            let three = try await Self.renderBoth("poll-editor-compact-three", size: .small, in: scene, window: window, into: folder)
            let transcript = window.pane.timeline.view.frame.height
            await scene.operate("scene.maximumPoll") {
                for index in 2..<20 {
                    window.pane.composer?.setPollChoice(index, "Option \(index + 1)")
                }
            }
            let twenty = try await Self.renderBoth("poll-editor-compact-twenty", size: .small, in: scene, window: window, into: folder)
            let maximumTranscript = window.pane.timeline.view.frame.height
            return (three + twenty, transcript, maximumTranscript)
        }

        // Assert
        #expect(run.value.0.count == 4)
        #expect(run.value.1 >= 96 && run.value.2 >= 96)
        for render in run.value.0 {
            let sidecar = render.output.sidecar
            let header = try #require(sidecar.views.first { $0.identifier == "fabric.part.poll-editor" && $0.visibility == .shown })
            let choices = try #require(sidecar.views.first { $0.identifier == "fabric.part.poll-choices" && $0.visibility == .shown })
            let cancel = try #require(sidecar.views.first { $0.identifier == "fabric.part.poll-cancel" && $0.visibility == .shown })
            let send = try #require(sidecar.views.first { $0.identifier == "fabric.part.composer-send" && $0.visibility == .shown })
            let glass = try #require(sidecar.views.first { $0.part == .composer && $0.visibility == .shown })
            let window = DesignRect(x: 0, y: 0, width: 760, height: 480)
            #expect(window.contains(glass.frame))
            #expect(window.contains(header.frame) && window.contains(choices.frame))
            #expect(window.contains(cancel.frame) && window.contains(send.frame))
            #expect((32..<108).contains(choices.frame.height))
            #expect(send.frame.y - header.frame.maxY >= 22)
            #expect(render.tinted)
            #expect(RenderedTranscript.drawn(in: sidecar).contains { $0.contains("Which day works for the crit?") })
        }
    }

    /// Glass-experiments' empty composer, whose placeholder ends "(not encrypted)", and the invite bar of Book Club in
    /// the composer's place, light and dark.
    @Test func composerRendersOtherConversations() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")
        let cases: [(CorpusRow, CorpusRoom, String)] = [(.glassExperiments, .glassExperiments, "not-encrypted"), (.invites, .bookClub, "invite-bar")]

        // Act
        var renders: [ComposerRender] = []
        for (row, room, state) in cases {
            let run = try await DesignScene.run(seeding: [.row(row)]) { scene, corpus in
                let session = corpus.session
                let manifest = corpus.manifest
                let window = try #require(scene.composition.window)
                await scene.show(try #require(manifest.rooms[room]), in: session)
                if state == "invite-bar" {
                    try await scene.settle("the invite bar") { window.pane.composerSurface.replacement != nil }
                } else {
                    try await scene.settle("the placeholder's encryption") { window.pane.composerSurface.subject.notEncrypted }
                }
                let outputs = try await Self.renderBoth(state, hasRows: state != "invite-bar", in: scene, window: window, into: folder)
                _ = try DesignAudits.write(outputs.map(\.output), surface: "s11-\(state)", context: .other, into: folder)
                return outputs
            }
            renders += run.value
        }

        // Assert
        #expect(renders.count == 4)
        for render in renders {
            let problems = Self.problems(of: render)
            #expect(problems.isEmpty, "\(render.output.sidecar.render): \(problems)")
        }
    }

    /// The owner's report of 2026-11-24: design-review's composer holding "Example of `this` done", light and dark. The
    /// code takes the inline code role's size, as the sent message does, and its chip meets the space before it, so the
    /// chip stands one space from "of" and not two.
    @Test func composerRendersInlineCodeAsSent() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: corpus.session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            for piece in ["Example of `this", "`", " done"] {
                await Self.type(piece, in: scene, window: window)
            }
            let outputs = try await Self.renderBoth("inline-code", in: scene, window: window, into: folder)
            _ = try DesignAudits.write(outputs.map(\.output), surface: "s11-inline-code", context: .other, into: folder)
            let view = try #require(window.pane.composer?.textView)
            let storage = try #require(view.storage)
            let chip = try #require(view.currentMarks().first { $0.kind == .inlineCode })
            let before = storage.attributedSubstring(from: NSRange(location: 0, length: 11)).size().width
            let font = try #require(storage.fontAttributes(in: NSRange(location: 11, length: 1))[.font] as? NSFont)
            return InlineCodeRun(renders: outputs, text: view.string, chipEdge: chip.rect.minX - view.textContainerOrigin.x, textBefore: before, codeSize: font.pointSize)
        }

        // Assert
        #expect(run.value.renders.count == 2)
        for render in run.value.renders {
            let problems = Self.problems(of: render)
            #expect(problems.isEmpty, "\(render.output.sidecar.render): \(problems)")
        }
        #expect(run.value.text == "Example of this done")
        #expect(abs(run.value.chipEdge - run.value.textBefore) <= 0.5, "chip edge \(run.value.chipEdge), \"Example of \" ends at \(run.value.textBefore)")
        #expect(run.value.codeSize == FabricFont.font(.inlineCode).pointSize)
    }

    /// What the inline code render read from the composer.
    struct InlineCodeRun {
        /// The two renders.
        let renders: [ComposerRender]
        /// The composer's text.
        let text: String
        /// The chip's leading edge from the start of the text.
        let chipEdge: CGFloat
        /// The width of the text before the code, its space included.
        let textBefore: CGFloat
        /// The code's point size.
        let codeSize: CGFloat
    }

    /// Four New Message states keep the title, recipient row and recovery line at the minimum window size.
    @Test func composerRendersNewMessageRecipients() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")
        let recipient = try UserId("@ava:example.org")
        let suspended = L10n.newMessageSuspendedLine(server: "example.org")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, _ in
            let window = try #require(scene.composition.window)
            var outputs: [ComposerRender] = []
            let steps: [(String, (NewMessagePaneController) -> Void)] = [
                ("new-message-empty", { _ in }),
                ("new-message-selected", { $0.field.add(PersonToken(user: recipient, name: "Ava Chen")) }),
                ("new-message-invalid", {
                    $0.field.text = "Unmatched recipient"
                    _ = $0.picker.commitTyped()
                }),
                ("new-message-suspended", { $0.restriction = suspended }),
            ]
            for (state, prepare) in steps {
                await scene.operate("scene.newMessage") { window.perform(.newMessage) }
                let pane = try #require(window.newMessage?.pane)
                await scene.operate("scene.newMessageState") { prepare(pane) }
                outputs += try await Self.renderBoth(state, size: .small, hasRows: false, in: scene, window: window, into: folder)
                let visibleNotice = state == "new-message-invalid" || state == "new-message-suspended"
                #expect(pane.notice.isHidden != visibleNotice)
                let base = NewMessagePaneController.titleRowHeight + NewMessagePaneController.toRowHeight + 1
                #expect(visibleNotice ? pane.headerHeight > base : pane.headerHeight == base)
                if state == "new-message-empty" {
                    let entry = pane.field.input
                    #expect(entry.placeholder.string == L10n.newMessageToPlaceholder())
                    #expect(entry.stringValue.isEmpty && !entry.isHiddenOrHasHiddenAncestor)
                    #expect(pane.view.bounds.contains(pane.view.convert(entry.bounds, from: entry)))
                }
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 8)
        for render in run.value {
            let drawn = RenderedTranscript.drawn(in: render.output.sidecar)
            #expect(render.output.sidecar.render.size == .small)
            #expect(drawn.contains(L10n.newMessagePaneTitle()))
            switch render.state {
            case "new-message-selected": #expect(drawn.contains("Ava Chen"))
            case "new-message-invalid": #expect(drawn.contains(L10n.newMessageUnknownChosen()))
            case "new-message-suspended": #expect(drawn.contains(suspended))
            default: #expect(drawn.contains(L10n.newMessageToLabel()))
            }
        }
    }

    /// The attachment's Remove action draws at rest, hovered, held, released away and keyboard focused.
    @Test func composerRendersAttachmentRemoveStates() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")
        let attachment = try #require(Self.attachmentFiles().first)

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: corpus.session)
            try await scene.settle("the composer") { window.pane.composer != nil }
            await scene.operate("scene.attachForRemove") { window.pane.composer?.attach([.file(attachment)]) }
            let chip = try #require(window.pane.composerSurface.chips.first)
            var outputs = try await Self.renderBoth("chip-remove-rest", in: scene, window: window, into: folder)
            let inside = chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
            let remove = chip.remove.frame
            let target = chip.convert(CGPoint(x: remove.midX, y: remove.midY), to: nil)
            let entry = try Self.attachmentPointer(at: inside)
            let move = try Self.attachmentPointer(at: target)
            let exit = try Self.attachmentPointer(at: .zero)
            await scene.operate("scene.hoverAttachmentRemove") {
                chip.mouseEntered(with: entry)
                chip.mouseMoved(with: move)
            }
            let reached = chip.remove.alphaValue == 1
            outputs += try await Self.renderBoth("chip-remove-hover", in: scene, window: window, into: folder)
            await scene.operate("scene.holdAttachmentRemove") { chip.remove.isHighlighted = true }
            outputs += try await Self.renderBoth("chip-remove-held", in: scene, window: window, into: folder)
            await scene.operate("scene.releaseAwayFromAttachment") {
                chip.remove.isHighlighted = false
                chip.mouseExited(with: exit)
            }
            let released = chip.remove.alphaValue == 0 && window.pane.composer?.attachments.count == 1
            outputs += try await Self.renderBoth("chip-remove-release-away", in: scene, window: window, into: folder)
            await scene.operate("scene.focusAttachmentRemove") { window.window?.makeFirstResponder(chip.remove) }
            let focused = chip.remove.alphaValue == 1 && window.window?.firstResponder === chip.remove
            outputs += try await Self.renderBoth("chip-remove-focus", in: scene, window: window, into: folder)
            return (outputs, reached, released, focused)
        }

        // Assert
        let (outputs, reached, released, focused) = run.value
        #expect(outputs.count == 10)
        #expect(reached && released && focused)
    }

    /// Supplies coordinates to the offscreen chip's direct pointer callbacks.
    private static func attachmentPointer(at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0))
    }

    /// Row 17's paced upload held at 40 percent (DESIGN.md 5.2): Slack's upload pill reads "Uploading" with the file's
    /// name and the percentage the transfer board counts, centred above the box with its bottom 14 pt above the box's top,
    /// in light and dark; the box keeps its height.
    @Test func composerRendersTheUploadRow() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: [.row(.delays)], entering: false)) { scene, corpus in
            let entry = try await corpus.enter(.pacedUpload)
            let window = try #require(scene.composition.window)
            try await scene.settle("the upload row") { (window.pane.composerSurface.uploads?.fraction ?? 0) > 0 }
            var outputs: [ComposerRender] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s11", state: "upload", appearance: appearance)
                let output = try await scene.render(RenderRequest(key: key), of: entry.window, into: folder)
                outputs.append(ComposerRender(state: "upload", output: output, tinted: window.pane.composerSurface.sendButton.isTinted))
            }
            let uploads = window.pane.composerSurface.uploads
            _ = try DesignAudits.write(outputs.map(\.output), surface: "s11-upload", context: .other, into: folder)
            try await entry.withdraw()
            return (outputs, uploads)
        }

        // Assert
        let (renders, uploads) = run.value
        #expect(uploads?.percentage == "40%")
        #expect(uploads.map { $0.label.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }.hasPrefix("Uploading ") } == true)
        #expect(renders.count == 2)
        for render in renders {
            let shown = render.output.sidecar.views.filter { $0.visibility == .shown }
            let glass = try #require(shown.first { $0.part == .composer }, "\(render.output.sidecar.render)")
            let pill = try #require(shown.first { $0.identifier == "fabric.part.composer-upload" }, "\(render.output.sidecar.render)")
            let pillBottom: Double = pill.frame.y + pill.frame.height
            let pillCentre: Double = pill.frame.x + pill.frame.width / 2
            let glassCentre: Double = glass.frame.x + glass.frame.width / 2
            #expect(glass.frame.height == 118, "\(render.output.sidecar.render)")
            #expect(pill.frame.height == 28 && abs(pillBottom - (glass.frame.y - 14)) < 0.5, "\(pill.frame) over \(glass.frame)")
            #expect(abs(pillCentre - glassCentre) <= 1, "\(pill.frame) over \(glass.frame)")
            let drawn = RenderedTranscript.drawn(in: render.output.sidecar)
            #expect(drawn.contains { $0.contains("40%") }, "\(drawn)")
        }
    }

    /// Slack's edit in place and keyboard focus ring (DESIGN.md C61, C55), light and dark: with "half a thought" in the
    /// box, Noor's newest message edited in its yellow row with Cancel and Save inside its box, the editor focused, while
    /// the box keeps the draft and its tinted Send; the box focused from the keyboard with Slack's sky blue ring, its
    /// line on the box's edge and its halo outside with nothing of it inside the box, as the PNG shows them; and in the
    /// thread card, Noor's reply edited in place and the card's box replying to Ben's reply.
    @Test func composerRendersEditsAndTheFocusRing() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")
        let tab = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                isARepeat: false, keyCode: 48))

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let designReview = try #require(manifest.rooms[.designReview])
            let root = try #require(ActionsRenders.threadRoot(in: manifest))
            let window = try #require(scene.composition.window)
            var outputs: [ComposerStateRender] = []
            await scene.show(designReview, in: session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            try await scene.settle("noor's own messages") { window.pane.timeline.displayed.contains { Self.editable($0) != nil } }
            await Self.type("half a thought", in: scene, window: window)
            let own = try #require(window.pane.timeline.displayed.last { Self.editable($0) != nil })
            let key = try #require(window.pane.timeline.model?.key)
            await scene.operate("scene.edit") { window.pane.perform(.edit, on: own, in: key) }
            outputs += try await Self.renderStates("edit", in: scene, window: window, into: folder)
            await scene.operate("scene.cancelEdit") { window.pane.inlineEditor?.cancel() }
            await scene.operate("scene.tabIntoTheBox") {
                window.pane.composerSurface.focusEvent = { tab }
                window.window?.makeFirstResponder(nil)
                if let composer = window.pane.composer {
                    window.window?.makeFirstResponder(composer.textView)
                }
            }
            outputs += try await Self.renderStates("focus-ring", in: scene, window: window, into: folder)
            await scene.operate("scene.clickAway") { window.window?.makeFirstResponder(window.pane.timeline.table) }
            await scene.show(designReview, at: .around(root), in: session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") { window.openThread(root, in: timelineKey) }
            try await scene.settle("the thread card's replies") {
                window.threadCard.timeline.displayed.contains { Self.editable($0) != nil } && window.threadCard.timeline.displayed.count >= 5
            }
            let reply = try #require(window.threadCard.timeline.displayed.compactMap(Self.editable).last)
            await scene.operate("scene.editInThread") { window.threadCard.editInPlace(reply) }
            outputs += try await Self.renderStates("thread-edit", in: scene, window: window, into: folder)
            await scene.operate("scene.cancelThreadEdit") { window.threadCard.inlineEditor?.cancel() }
            let answered = try #require(window.threadCard.timeline.displayed.compactMap { item -> EventId? in
                guard case .message(let message) = item.content, message.header.authorship != .own, let event = item.shownEvent, event != root else {
                    return nil
                }
                return event
            }.first)
            await scene.operate("scene.replyInThread") { _ = window.threadCard.composer?.beginReply(to: answered, thread: .thread(root: root)) }
            outputs += try await Self.renderStates("thread-box-reply", in: scene, window: window, into: folder)
            _ = try DesignAudits.write(outputs.map(\.output), surface: "s11-edit", context: .other, into: folder)
            return outputs
        }

        // Assert
        let renders = run.value
        #expect(renders.map(\.state) == ["edit", "edit", "focus-ring", "focus-ring", "thread-edit", "thread-edit", "thread-box-reply", "thread-box-reply"])
        for render in renders {
            let drawn = RenderedTranscript.drawn(in: render.output.sidecar)
            let name = render.output.sidecar.render
            switch render.state {
            case "edit":
                #expect(render.editing && render.draft == "half a thought" && render.tinted, "\(name)")
                #expect(render.editorFocused, "\(name): the first responder is \(render.responder)")
                #expect(drawn.contains("Save") && drawn.contains("Cancel"), "\(name): \(drawn)")
            case "focus-ring":
                #expect(render.ring, "\(name)")
                let ring = render.ringSample
                #expect(ring?.lineIsSkyBlue == true && ring?.haloIsBlue == true && ring?.insideIsNeutral == true, "\(name): \(String(describing: ring))")
            case "thread-edit":
                #expect(render.threadEditing && drawn.contains("Save"), "\(name): \(drawn)")
                #expect(render.editorFocused, "\(name): the first responder is \(render.responder)")
            default:
                #expect(drawn.contains { $0.hasPrefix("Replying to") } || drawn.contains { $0.hasPrefix("Reply…") }, "\(name): \(drawn)")
            }
        }
    }

    /// The box's autocomplete list and emoji picker (DESIGN.md C58, C50), light and dark, each drawn in a window of its own
    /// (the list's never-key panel, the picker's popover content on the card's colour, since the popover is never shown
    /// off screen): `:circle` with its first row chosen and the typed part marked, `@` with the room's people, the picker
    /// with the first emoji hovered and previewed, filtered by "heart", and with Skin Tone's hands open.
    @Test func composerRendersSuggestionsAndTheEmojiPicker() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "composer")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: corpus.session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            let composer = try #require(window.pane.composer)
            var outputs: [RenderOutput] = []
            var lists: [[String]] = []
            for (state, text) in [("suggestions-emoji", "Shipping it :circle"), ("suggestions-people", "@a")] {
                await Self.clear(in: scene, window: window)
                await Self.type(text, in: scene, window: window)
                try await scene.settle("the \(state) list") { !composer.suggestions.isEmpty }
                lists.append(composer.suggestions.map(\.title))
                let panel = composer.autocompletePanel
                for appearance in RenderSet.a.appearances {
                    let size = DesignSize(width: Int(panel.frame.width), height: Int(panel.frame.height))
                    let key = try RenderKey(surface: "s11", state: state, appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), of: panel, into: folder))
                }
            }
            await Self.clear(in: scene, window: window)
            await scene.operate("scene.emoji") { window.pane.composerSurface.emojiButton.performClick(nil) }
            let picker = try #require(composer.emojiPicker)
            let host = Self.pickerWindow(picker.pickerView)
            let grid = picker.pickerView.grid
            let first = try #require(grid.layout.items.first)
            await scene.operate("scene.hover") { grid.hover(at: CGPoint(x: first.frame.midX, y: first.frame.midY)) }
            var previews: [String] = []
            for (state, step) in [("emoji-picker", ""), ("emoji-picker-search", "heart"), ("emoji-picker-skin-tone", "tones")] {
                await scene.operate("scene.pickerStep") {
                    if step == "tones" {
                        picker.pickerView.filter("")
                        picker.pickerView.search.stringValue = ""
                        picker.pickerView.skinToneButton.performClick(nil)
                    } else if !step.isEmpty {
                        picker.pickerView.search.stringValue = step
                        picker.pickerView.filter(step)
                    }
                    picker.pickerView.layoutSubtreeIfNeeded()
                }
                previews.append(picker.pickerView.previewShortcode.stringValue)
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: "s11", state: state, appearance: appearance, size: DesignSize(width: 361, height: 480))
                    outputs.append(try await scene.render(RenderRequest(key: key), of: host, into: folder))
                }
            }
            await scene.operate("scene.closePicker") { picker.close() }
            _ = try DesignAudits.write(outputs, surface: "s11-pickers", context: .other, into: folder)
            return (outputs, lists, previews)
        }

        // Assert
        let (outputs, lists, previews) = run.value
        #expect(outputs.count == 10)
        #expect(lists.first?.first.map { $0.contains("circle") } == true, "\(lists)")
        #expect(lists.last?.isEmpty == false, "\(lists)")
        #expect(previews == [":grinning:", ":heart:", ""], "\(previews)")
        for (index, output) in outputs.prefix(4).enumerated() {
            let drawn = RenderedTranscript.drawn(in: output.sidecar)
            let first = lists.indices.contains(index / 2) ? lists[index / 2].first : nil
            #expect(first.map { title in drawn.contains { $0.hasPrefix(title) } } == true, "\(output.sidecar.render): \(drawn)")
        }
    }

    /// A window that is never shown, holding `picker` on the card's colour, the opaque stand-in for the popover's glass in
    /// a render.
    static func pickerWindow(_ picker: NSView) -> NSWindow {
        let window = FixtureWindows.make(size: DesignSize(width: 361, height: 480), styleMask: [.borderless])
        let card = ComposerFillView(fill: .cardBackground, radius: 0)
        card.frame = CGRect(x: 0, y: 0, width: 361, height: 480)
        picker.frame = card.bounds
        card.addSubview(picker)
        window.contentView = card
        return window
    }

    /// The message an item lets the account edit: its own text message.
    static func editable(_ item: TimelineItem) -> EditableMessage? {
        guard case .message(let message) = item.content, message.header.authorship == .own, let event = item.shownEvent else {
            return nil
        }
        return EditableMessage(event: event, document: message.document, mentions: message.mentions)
    }

    /// Renders `state` light and dark, noting the edit, the box's draft, Send's tint and the focus ring.
    static func renderStates(_ state: String, in scene: DesignScene, window: MainWindowController, into folder: RenderRunFolder) async throws -> [ComposerStateRender] {
        var outputs: [ComposerStateRender] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s11", state: state, appearance: appearance)
            let output = try await scene.render(RenderRequest(key: key), into: folder)
            let surface = window.pane.composerSurface
            let editor = window.pane.inlineEditor ?? window.threadCard.inlineEditor
            let responder = window.window?.firstResponder
            let editorFocused = editor.map { responder === $0.composer.textView && $0.view.textFocused } ?? false
            let ringSample = state == "focus-ring" ? RingSample(output: output, box: surface.glassContainer, window: window.window) : nil
            outputs.append(
                ComposerStateRender(
                    state: state, output: output, editing: window.pane.inlineEditor != nil, threadEditing: window.threadCard.inlineEditor != nil,
                    draft: window.pane.composer?.textView.string ?? "", tinted: surface.sendButton.isTinted, ring: !surface.focusRing.isHidden,
                    editorFocused: editorFocused, responder: responder.map { String(describing: Swift.type(of: $0)) } ?? "none", ringSample: ringSample))
        }
        return outputs
    }

    /// Renders `state` light and dark at `size`; a conversation without rows (an invite's) is rendered once the scene
    /// rests, without waiting for rows it will never have (the scene's main-window render waits for the shown room's
    /// rows, so it is drawn through the renderer directly).
    static func renderBoth(
        _ state: String, size: DesignSize = .standard, hasRows: Bool = true, in scene: DesignScene, window: MainWindowController, into folder: RenderRunFolder
    ) async throws -> [ComposerRender] {
        var outputs: [ComposerRender] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s11", state: state, appearance: appearance, size: size)
            let output =
                if state == "poll-editor-maximum" {
                    try await Self.renderFocusedPoll(RenderRequest(key: key), in: scene, window: window, into: folder)
                } else if hasRows {
                    try await scene.render(RenderRequest(key: key), into: folder)
                } else {
                    try await Self.renderWithoutRows(RenderRequest(key: key), of: try #require(window.window), in: scene, into: folder)
                }
            outputs.append(ComposerRender(state: state, output: output, tinted: window.pane.composerSurface.sendButton.isTinted))
        }
        return outputs
    }

    /// Sets native focus after the scene settles so the render captures the active choice on the same turn.
    private static func renderFocusedPoll(
        _ request: RenderRequest, in scene: DesignScene, window: MainWindowController, into folder: RenderRunFolder
    ) async throws -> RenderOutput {
        let target = request.key.size
        let size = CGSize(width: CGFloat(target.width), height: CGFloat(target.height))
        let pollWindow = try #require(window.window)
        await scene.operate("scene.maximumPollSize") {
            pollWindow.setFrame(CGRect(origin: pollWindow.frame.origin, size: size), display: false)
            pollWindow.layoutIfNeeded()
        }
        try await scene.waitForRenderable()
        let first = try #require(window.pane.composerSurface.pollRow.fields.first as? ComposerPollChoiceField)
        try #require(pollWindow.makeFirstResponder(first))
        #expect(first.showsFocus && first.layer?.borderWidth == 1)
        return try WindowRenderer.render(pollWindow, request, into: folder)
    }

    /// Renders `window`, already in the request's appearance, once the scene rests.
    static func renderWithoutRows(_ request: RenderRequest, of window: NSWindow, in scene: DesignScene, into folder: RenderRunFolder) async throws -> RenderOutput {
        await scene.rest()
        return try WindowRenderer.render(window, request, into: folder)
    }

    /// Types `text` at the end of the composer's text, as the keyboard would.
    static func type(_ text: String, in scene: DesignScene, window: MainWindowController) async {
        await scene.operate("scene.type") {
            guard let composer = window.pane.composer else {
                return
            }
            composer.textView.insertText(text, replacementRange: NSRange(location: composer.textView.string.utf16.count, length: 0))
        }
    }

    /// Selects the composer's text and deletes it, as Select All and Delete would.
    static func clear(in scene: DesignScene, window: MainWindowController) async {
        await scene.operate("scene.clear") {
            window.pane.composer?.textView.selectAll(nil)
            window.pane.composer?.textView.deleteBackward(nil)
        }
    }

    /// What `render` fails to draw of its state.
    static func problems(of render: ComposerRender) -> [String] {
        let sidecar = render.output.sidecar
        let glass: [SidecarView] = sidecar.views.filter { view in view.part == .composer && view.visibility == .shown }
        guard glass.count == 1, let shape = glass.first else {
            return ["\(glass.count) composer glass views"]
        }
        let height: Double = shape.frame.height
        let drawn: [String] = RenderedTranscript.drawn(in: sidecar)
        var problems: [String] = []
        switch render.state {
        case "empty":
            if height != 118 { problems.append("height \(height)") }
            if !drawn.contains(where: { text in text.hasPrefix("Message") && text.contains("Design Review") && !text.contains("not encrypted") }) {
                problems.append("no placeholder naming Design Review in \(drawn)")
            }
            if render.tinted { problems.append("Send tinted while empty") }
        case "one-line":
            if height != 118 { problems.append("height \(height)") }
            if !render.tinted { problems.append("Send untinted with text") }
            if !drawn.contains(where: { text in text.contains("to add a new line") }) { problems.append("no new-line hint in \(drawn)") }
        case "two-rows", "formatting", "reply", "notice", "chips":
            if height <= 118 { problems.append("height \(height) does not grow past one line") }
        case "thread-reply":
            if height <= 118 { problems.append("height \(height) has no reply row") }
            if !drawn.contains(where: { text in text.hasPrefix("Replying in thread to") }) { problems.append("no thread row in \(drawn)") }
            if !drawn.contains(where: { text in text.hasPrefix("Reply…") }) { problems.append("no Reply… placeholder in \(drawn)") }
        case "poll-editor":
            if height <= 118 { problems.append("height \(height) has no poll editor") }
            if !render.tinted { problems.append("Send untinted with a question and two choices") }
            for text in ["Poll", "Which day works for the crit?", "Tuesday", "Wednesday"] where !drawn.contains(where: { $0.contains(text) }) {
                problems.append("\(text) not drawn in \(drawn)")
            }
        case "poll-editor-maximum":
            let size = sidecar.render.size
            let window = DesignRect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            let header = sidecar.views.first { $0.identifier == "fabric.part.poll-editor" && $0.visibility == .shown }
            let choices = sidecar.views.first { $0.identifier == "fabric.part.poll-choices" && $0.visibility == .shown }
            let send = sidecar.views.first { $0.identifier == "fabric.part.composer-send" && $0.visibility == .shown }
            let cancel = sidecar.views.first { $0.identifier == "fabric.part.poll-cancel" && $0.visibility == .shown }
            if !window.contains(shape.frame) { problems.append("poll glass is outside the window") }
            if let choices, let header, let send, let cancel {
                for part in [header, choices, send] where !Self.containsRounded(part.frame, in: shape.frame) {
                    problems.append("\(part.identifier ?? part.className) \(part.frame) is outside the glass \(shape.frame)")
                }
                if !Self.containsRounded(cancel.frame, in: header.frame) {
                    problems.append("poll Cancel \(cancel.frame) is outside \(header.frame)")
                }
                if choices.frame.y - header.frame.y != 36 || choices.frame.height < 32 || choices.frame.height >= 754 {
                    problems.append("unbounded or clipped choice viewport \(choices.frame)")
                }
                if send.frame.y - header.frame.maxY < 22 { problems.append("no room for one full question line") }
            } else {
                problems.append("missing poll header, choice viewport or Send")
            }
            if !render.tinted || !drawn.contains(where: { $0.contains("Which day works for the crit?") }) {
                problems.append("poll question and Send must remain available")
            }
            let outlinedChoices = sidecar.views.filter { $0.identifier == "fabric.part.poll-choice" && $0.layer.effects.contains(.border) }
            if outlinedChoices.count != 1 { problems.append("the poll must show exactly one focused option") }
        case "not-encrypted":
            if !drawn.contains(where: { text in text.hasSuffix("(not encrypted)") }) { problems.append("no (not encrypted) in \(drawn)") }
        case "invite-bar":
            if !drawn.contains(where: { text in text.localizedCaseInsensitiveContains("invite") }) { problems.append("no invite line in \(drawn)") }
        default:
            break
        }
        return problems
    }

    /// The sidecar rounds the origin and size separately to hundredths of a point.
    private static func containsRounded(_ part: DesignRect, in whole: DesignRect) -> Bool {
        let tolerance = 0.01
        return part.x >= whole.x - tolerance && part.y >= whole.y - tolerance
            && part.maxX <= whole.maxX + tolerance && part.maxY <= whole.maxY + tolerance
    }

    /// A 2.4 MB PDF, a photo and a video for the chips, in the test's scratch folder; the video holds no movie, so the
    /// scene gives its frame and length (`videoFrame`).
    static func attachmentFiles() throws -> [URL] {
        let folder = try TestScratch.newFolder(named: "composer-chips")
        let pdf = folder.appendingPathComponent("spec-review.pdf")
        try Data(count: 2_400_000).write(to: pdf)
        let photo = folder.appendingPathComponent("dark-capture.png")
        let image = NSImage(size: CGSize(width: 120, height: 120), flipped: false) { rect in
            NSGradient(starting: NSColor(srgbRed: 0.29, green: 0.08, blue: 0.29, alpha: 1), ending: NSColor(srgbRed: 0.07, green: 0.39, blue: 0.64, alpha: 1))?
                .draw(in: rect, angle: 45)
            return true
        }
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: photo)
        let video = folder.appendingPathComponent("walkthrough.mov")
        try Data(count: 4_096).write(to: video)
        return [pdf, photo, video]
    }
}

extension ComposerRenders {
    /// A clip's first frame: a dark stage with a lighter window on it, as a screen recording's frame reads.
    static func videoFrame() -> CGImage? {
        let image = NSImage(size: CGSize(width: 120, height: 120), flipped: false) { rect in
            NSColor(srgbRed: 0.16, green: 0.20, blue: 0.27, alpha: 1).setFill()
            rect.fill()
            NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1).setFill()
            CGRect(x: 18, y: 30, width: 84, height: 60).fill()
            NSColor(srgbRed: 0.29, green: 0.60, blue: 0.80, alpha: 1).setFill()
            CGRect(x: 26, y: 70, width: 40, height: 10).fill()
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.cgImage
    }
}

/// One render of the composer's run.
struct ComposerRender {
    /// The state rendered.
    let state: String
    /// The render.
    let output: RenderOutput
    /// Whether Send was tinted.
    let tinted: Bool
}

/// What the composer's run produced.
struct ComposerRun {
    /// The renders.
    let renders: [ComposerRender]
    /// The critic packet.
    let packet: CriticPacket
}

/// One render of the edit and focus states.
struct ComposerStateRender {
    /// The state rendered.
    let state: String
    /// The render.
    let output: RenderOutput
    /// Whether the conversation showed an edit in place.
    let editing: Bool
    /// Whether the thread card showed an edit in place.
    let threadEditing: Bool
    /// The conversation box's text.
    let draft: String
    /// Whether the conversation box's Send was tinted.
    let tinted: Bool
    /// Whether the conversation box's focus ring showed.
    let ring: Bool
    /// Whether the edit's text had the keyboard focus, as the editor drew it, when rendered.
    let editorFocused: Bool
    /// The window's first responder when rendered, for a failure's message.
    let responder: String
    /// The focus ring's pixels at the middle of the box's top edge, in the focus-ring renders.
    let ringSample: RingSample?
}

/// The pixels of the message box's focus ring in a render's PNG, at the middle of the box's top edge: the line half a
/// point inside the box's edge, the halo 2 pt outside it, and the box 3 pt inside.
struct RingSample: CustomStringConvertible {
    /// The line.
    let line: SRGBColour?
    /// The halo.
    let halo: SRGBColour?
    /// Inside the box.
    let inside: SRGBColour?

    /// The samples of `output`'s PNG round `box`, a view of `window`.
    @MainActor
    init(output: RenderOutput, box: NSView, window: NSWindow?) {
        let pixels = output.criticPixels
        let frame = box.convert(box.bounds, to: nil)
        let height = window?.frame.height ?? 0
        let scale = CGFloat(pixels.scale)
        let x = Int((frame.midX * scale).rounded(.down))
        func row(below top: CGFloat) -> Int {
            Int(((height - frame.maxY + top) * scale).rounded(.down))
        }
        line = pixels.colour(x: x, y: row(below: 0.5))
        halo = pixels.colour(x: x, y: row(below: -2))
        inside = pixels.colour(x: x, y: row(below: 3))
    }

    /// Whether the line is Slack's sky blue (`composer/051`, #46CFE7), within 0.12 in each channel.
    var lineIsSkyBlue: Bool {
        guard let line else {
            return false
        }
        return abs(line.red - 0x46 / 255.0) < 0.12 && abs(line.green - 0xCF / 255.0) < 0.12 && abs(line.blue - 0xE7 / 255.0) < 0.12
    }

    /// Whether the halo is tinted towards the blue: its blue at least 0.1 over its red.
    var haloIsBlue: Bool {
        guard let halo else {
            return false
        }
        return halo.blue - halo.red > 0.1
    }

    /// Whether the box inside the line is untinted by the ring: its blue within 0.06 of its red.
    var insideIsNeutral: Bool {
        guard let inside else {
            return false
        }
        return abs(inside.blue - inside.red) < 0.06
    }

    /// The samples, for a failure's message.
    var description: String {
        "line \(String(describing: line)), halo \(String(describing: halo)), inside \(String(describing: inside))"
    }
}
