import AppKit
import FabricComponents
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// The sheets', alerts' and toasts' controls under the pointer (hover batch B22; the lead's rules of 2026-11-13, DESIGN
/// C67, C68, C70, 3.18.1, 3.32.5): each sheet is laid out in the window the app shows it in (a prompt's and the quit
/// dialog's own sheet window, the verification sheet's hosting controller in a sheet window, the delete modal over a
/// window's content), and the pointer moves through it as AppKit tracks it (`PointerPath`). What each control draws is
/// read from its layer or its pixels, and the pointer's shape from what its `PointerHand` decides at the point; nothing
/// reaches the screen or the real pointer.
@MainActor
struct SheetPointerTests {
    /// A prompt's close × and green action each light only while the pointer is over it (C67: `rowHover` on the quiet
    /// button, the green one a step darker) and Cancel keeps its fill as Slack's outlined button does, all showing the
    /// hand there; moving on puts the one left back,
    /// leaving the sheet puts every one back, a press draws the pressed look, a disabled button neither lights nor shows
    /// the hand, and a view lying over a button keeps it dark and the arrow showing, as a click there would not reach it.
    /// The pointer arriving on a button costs two window hit tests (its enter and its move), and none elsewhere. Both
    /// orders of AppKit's exits and enters.
    @Test(arguments: PointerPath.Order.allCases)
    func promptButtonsLightOnlyUnderThePointer(order: PointerPath.Order) throws {
        // Arrange
        let prompt = PromptSheet(question: PromptQuestion(title: "Rename this conversation?", detail: "Everyone sees the new name.", confirm: "Rename", cancel: "Cancel"))
        let window = Self.laidOut(prompt.window)
        let sheet = try #require(prompt.sheet)
        let cancel = try #require(prompt.buttons.first { $0.title == "Cancel" })
        let confirm = try #require(prompt.confirmButton)
        let controls = [sheet.close, cancel, confirm]
        let pointer = PointerPath(window: window, order: order)
        let outside = CGPoint(x: 4, y: 4)

        // Act
        HoverWork.reset()
        var looks: [[ContentButtonState?]] = []
        for target in [nil, cancel, confirm, sheet.close, nil] as [FormButton?] {
            pointer.move(to: target.map(Self.middle) ?? outside)
            looks.append(controls.map(Self.look))
        }
        let hitTests = HoverWork.hitTests
        let hands = controls.map { $0.pointerHand.shape(at: Self.middle(of: $0)) }
        let handOutside = cancel.pointerHand.shape(at: outside)
        pointer.move(to: Self.middle(of: cancel))
        cancel.highlight(true)
        let pressed = Self.look(of: cancel)
        cancel.highlight(false)
        let released = Self.look(of: cancel)
        pointer.move(to: outside)
        cancel.isEnabled = false
        pointer.move(to: Self.middle(of: cancel))
        let disabled = (Self.look(of: cancel), cancel.pointerHand.shape(at: Self.middle(of: cancel)))
        cancel.isEnabled = true
        pointer.move(to: outside)
        let content = try #require(window.contentView)
        content.addSubview(NSView(frame: content.convert(confirm.bounds, from: confirm)), positioned: .above, relativeTo: nil)
        pointer.move(to: Self.middle(of: confirm))
        let covered = (Self.look(of: confirm), confirm.pointerHand.shape(at: Self.middle(of: confirm)))
        window.close()

        // Assert
        #expect(
            looks == [
                [.rest, .rest, .rest], [.rest, .rest, .rest], [.rest, .rest, .hovered], [.hovered, .rest, .rest], [.rest, .rest, .rest],
            ], "\(looks)")
        #expect(hitTests <= 6, "\(hitTests) window hit tests over three buttons")
        #expect(hands == [.pointingHand, .pointingHand, .pointingHand], "\(hands)")
        #expect(handOutside == .arrow)
        #expect(pressed == .pressed && released == .rest, "\(String(describing: pressed)) then \(String(describing: released))")
        #expect(disabled.0 == .rest && disabled.1 == .arrow)
        #expect(covered.0 == .rest && covered.1 == .arrow, "\(covered)")
    }

    /// A new DM's send action stays visually primary even though a second Return must never send it.
    @Test func safeReturnDoesNotMakeCancelTheAffirmativeButton() throws {
        // Arrange
        let question = PromptQuestion(title: "Start this direct message?", detail: "", confirm: "Create and Send", cancel: "Cancel", defaultButton: .cancel)

        // Act
        let prompt = PromptSheet(question: question)
        let window = Self.laidOut(prompt.window)
        let cancel = try #require(prompt.cancelButton)
        let confirm = try #require(prompt.confirmButton)
        defer { window.close() }

        // Assert
        #expect(cancel.style == .outlined && cancel.keyEquivalent == "\r")
        #expect(confirm.style == .green && confirm.keyEquivalent.isEmpty)
        #expect(window.initialFirstResponder === cancel)
        #expect(confirm.refusesFirstClick)
    }

    /// A prompt with a green action opens with it holding Slack's focus ring (`states/053`), which moves off as soon as
    /// another control or text holds the keyboard; a prompt with a field opens in the field, ringless; a red action never
    /// opens ringed. The quit dialog's Quit Anyway (red, its default) opens ringed (`states/046`) and loses the ring the
    /// same way, and so does the green action when Tab gives Cancel the keyboard (where the Mac's keyboard navigation lets a
    /// button take it). The keyboard's first holder is the window's initial first responder, so the sheet starts with it.
    @Test func dialogsOpenWithTheirPrimaryRingedUntilTheKeyboardMoves() async throws {
        // Arrange
        let green = PromptSheet(question: PromptQuestion(title: "Join #design?", detail: "", confirm: "Join", cancel: "Cancel"))
        let red = PromptSheet(question: PromptQuestion(title: "Leave #design?", detail: "", confirm: "Leave", cancel: "Cancel", destructive: true))
        let field = FormTextBox(placeholder: "Name")
        let withField = PromptSheet(question: PromptQuestion(title: "Rename", detail: "", confirm: "Save", cancel: "Cancel"), field: field)
        let concern = try QuitAlertTests.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let model = try #require(await QuitSheetModel.prepare(concerns: [concern], suppression: RecordingSuppression()))
        let quit = QuitAlertTests.dialog(model)

        // Act
        let windows = [green.window, red.window, withField.window, quit.window].map { Self.laidOut($0) }
        windows.forEach { $0.makeFirstResponder($0.initialFirstResponder) }
        let rings = [green.confirmButton, red.confirmButton, withField.confirmButton, quit.buttons.last].map { $0?.drawsFocusRing }
        let openers = windows.map { $0.initialFirstResponder }
        let typing = NSTextField(frame: CGRect(x: 0, y: 0, width: 80, height: 20))
        windows[3].contentView?.addSubview(typing)
        windows[3].makeFirstResponder(typing)
        let quitWhileTyping = quit.buttons.last?.drawsFocusRing
        windows[3].makeFirstResponder(nil)
        let quitAgain = quit.buttons.last?.drawsFocusRing
        windows[0].makeFirstResponder(green.buttons.first)
        let greenAfterTab = green.buttons.first.map { windows[0].firstResponder === $0 } == true ? green.confirmButton?.drawsFocusRing : nil
        windows.forEach { $0.close() }

        // Assert
        #expect(rings == [true, false, false, true], "\(rings)")
        #expect(openers[0] === green.confirmButton)
        #expect(openers[1] == nil || openers[1] !== red.confirmButton)
        #expect(openers[2] === field.field)
        #expect(openers[3] === quit.buttons.last)
        #expect(quitWhileTyping == false && quitAgain == true)
        #expect(greenAfterTab == nil || greenAfterTab == false)
    }

    /// Slack's one-button alert opens with its OK unringed (`states/058`), unlike its questions, whose primary opens ringed
    /// (`states/046`): a failure told with OK alone, such as a ban the server refused, opens with no ring and nothing of
    /// the sheet holding the keyboard, and Return still answers OK (C-425: the refused ban's OK opened wearing the ring).
    /// An alert with a second button is a question and opens with its OK ringed. Fails if a one-button alert or message
    /// opens ringed or with OK holding the keyboard, if Return stops answering it, or if the question loses its ring.
    @Test func aOneButtonAlertOpensWithItsOKUnringed() async throws {
        // Arrange
        let alert = PromptSheet(alert: "Fabric couldn’t ban Field Reviewer.", detail: "You are not allowed to do that here.", ok: "OK", other: nil)
        let message = PromptSheet(message: "Fabric couldn’t open the link.", ok: "OK")
        let question = PromptSheet(alert: "Open the link?", detail: "", ok: "Open", other: "Cancel")
        var answers: [NSApplication.ModalResponse] = []
        alert.onEnd = { answers.append($0) }

        // Act
        let windows = [alert.window, message.window, question.window].map { Self.laidOut($0) }
        windows.forEach { $0.makeFirstResponder($0.initialFirstResponder) }
        let rings = [alert, message, question].map { $0.confirmButton?.drawsFocusRing }
        let holders = zip(windows, [alert, message]).map { window, sheet in window.firstResponder === sheet.confirmButton }
        let alertWindow = try checked(0, of: windows, "the one-button alert's window")
        let returned = alertWindow.performKeyEquivalent(with: try ProfilePhotoTests.key("\r", code: 36))
        await ProfilePhotoTests.mainQueueTurn()
        windows.forEach { $0.close() }

        // Assert
        #expect(rings == [false, false, true], "\(rings)")
        #expect(holders == [false, false], "\(holders)")
        #expect(returned && answers == [.alertFirstButtonReturn], "\(returned) \(answers)")
    }

    /// A choice row's radio and its words (a click on them presses the radio) show the hand while the radio is enabled
    /// and the arrow once it is not; Slack's switch shows the hand. The system's focus ring follows each one's own shape:
    /// the radio's circle (its corners stay out) and the switch's pill (its corners stay out).
    @Test func choiceRowsAndSwitchesShowTheHandAndRingTheirShape() throws {
        // Arrange
        let row = FormChoiceRow(title: "Anyone", line: "Anyone can find and join.", selected: false, target: nil, action: nil)
        let toggle = FormToggle()
        let column = FormKit.column([row, toggle], spacing: 20)
        column.frame = CGRect(x: 0, y: 0, width: 360, height: 140)
        let window = Self.window(holding: column)
        let label = Self.middle(of: row.label)

        // Act
        let shapes = [row.pointerHand.shape(at: Self.middle(of: row.radio)), row.wordsHand.shape(at: label), toggle.pointerHand.shape(at: Self.middle(of: toggle))]
        row.radio.isEnabled = false
        let disabled = [row.pointerHand.shape(at: Self.middle(of: row.radio)), row.wordsHand.shape(at: label)]
        let radioMask = try Self.focusMask(of: row.radio)
        let toggleMask = try Self.focusMask(of: toggle)
        let rings = (row.radio.focusRingType, toggle.focusRingType)
        window.close()

        // Assert
        #expect(shapes == [.pointingHand, .pointingHand, .pointingHand], "\(shapes)")
        #expect(disabled == [.arrow, .arrow])
        #expect(radioMask.centre && !radioMask.corner)
        #expect(toggleMask.centre && !toggleMask.corner)
        #expect(rings.0 != .none && rings.1 != .none)
    }

    /// A Settings tab card row tints `rowHover` while its "Edit" link is under the pointer (`channel-management/021`), one
    /// step more while the link is pressed; only that row tints, the tint goes when the pointer leaves, and the link shows
    /// the hand. Both orders of AppKit's exits and enters.
    @Test(arguments: PointerPath.Order.allCases)
    func settingsCardTintsOnlyTheHoveredLinksRow(order: PointerPath.Order) throws {
        // Arrange
        let edit = #selector(NSResponder.cancelOperation(_:))
        let card = SettingsCardView.make(
            rows: [
                .label(label: "Name", value: "design", placeholder: false, line: nil, glyph: nil, link: ("Edit", edit), monospaced: false),
                .label(label: "Topic", value: "Weekly", placeholder: false, line: nil, glyph: nil, link: ("Edit", edit), monospaced: false),
            ], target: nil, readOnly: false)
        card.frame = CGRect(x: 0, y: 0, width: 480, height: 200)
        let window = Self.window(holding: card)
        let rows = Self.descendants(of: card).filter {
            $0.accessibilityRole() == .group && ["Name, design", "Topic, Weekly"].contains($0.accessibilityLabel() ?? "")
        }
        let links = Self.descendants(of: card).compactMap { $0 as? LinkButton }
        let pointer = PointerPath(window: window, order: order)
        let appearance = DesignAppearance(card.effectiveAppearance)
        let tint = { (state: ContentButtonState) in ContentButtonLook.fill(of: .plain, in: state, appearance: appearance)?.cgColor }
        let tints = { rows.map { row in ContentButtonState.allCases.first { state in row.layer?.backgroundColor == tint(state) } ?? .rest } }

        // Act
        let rest = tints()
        pointer.move(to: Self.middle(of: links[1]))
        let overSecond = tints()
        let hand = links[1].pointerHand.shape(at: Self.middle(of: links[1]))
        links[1].highlight(true)
        let pressed = tints()
        links[1].highlight(false)
        pointer.move(to: Self.middle(of: links[0]))
        let overFirst = tints()
        pointer.move(to: CGPoint(x: 2, y: 2))
        let after = tints()
        window.close()

        // Assert
        #expect(rows.count == 2 && links.count == 2)
        #expect(rest == [.rest, .rest])
        #expect(overSecond == [.rest, .hovered], "\(overSecond)")
        #expect(pressed == [.rest, .pressed])
        #expect(overFirst == [.hovered, .rest], "\(overFirst)")
        #expect(after == [.rest, .rest])
        #expect(hand == .pointingHand)
    }

    /// The verification sheet's buttons are C67's: while comparing, They Don't Match (outlined) fills `rowHover` and They
    /// Match (green) darkens a step only while the pointer is over each, with the hand; while an answer waits They Match is
    /// Slack's disabled primary (`primaryDisabledFill`) under the pointer, with the arrow. They keep their titles for VoiceOver, and neither answers Return.
    @Test func verificationButtonsLightUnderThePointerAndRestWhileAnAnswerWaits() async throws {
        // Arrange
        let time = ManualTimeSource()
        let gateway = ScriptedVerificationGateway { .accepted }
        let model = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: try FlowID("flow-1"), phase: Self.comparing), gateway: gateway, languages: ["en"], time: time.timeSource)
        let controller = FormHosting.verification(model, cameras: AbsentQRCodeCameras()) {}
        let window = Self.laidOut(SheetWindow(contentViewController: controller))
        let buttons = Self.descendants(of: controller.view).compactMap { $0 as? FormButton }
        let mismatch = try #require(buttons.first { $0.title == VerificationCopy.mismatch })
        let match = try #require(buttons.first { $0.title == VerificationCopy.match })
        let pointer = PointerPath(window: window)

        // Act
        var looks: [[ContentButtonState?]] = []
        for target in [mismatch, match, nil] as [FormButton?] {
            pointer.move(to: target.map(Self.middle) ?? CGPoint(x: 2, y: 2))
            looks.append([mismatch, match].map(Self.look))
        }
        let hands = [mismatch, match].map { $0.pointerHand.shape(at: Self.middle(of: $0)) }
        let styles = (mismatch.style, match.style)
        let keys = (mismatch.keyEquivalent, match.keyEquivalent)
        let reading = (match.cell?.accessibilityRole(), match.title)
        window.close()
        model.perform(.confirmSas)
        await model.settled()
        await time.settle()
        let pending = FormHosting.verification(model, cameras: AbsentQRCodeCameras()) {}
        let pendingWindow = Self.laidOut(SheetWindow(contentViewController: pending))
        let waiting = Self.descendants(of: pending.view).compactMap { $0 as? FormButton }.first { $0.title == VerificationCopy.match }
        if let waiting {
            PointerPath(window: pendingWindow).move(to: Self.middle(of: waiting))
        }
        let disabledFill = { (button: FormButton) in
            button.layer?.backgroundColor == FabricColor.resolved(.primaryDisabledFill, in: DesignAppearance(button.effectiveAppearance)).color.cgColor
        }
        let whileWaiting = waiting.map { ($0.isEnabled, disabledFill($0), $0.pointerHand.shape(at: Self.middle(of: $0))) }
        let pendingAction = model.state.pending
        pendingWindow.close()

        // Assert
        #expect(looks == [[.hovered, .rest], [.rest, .hovered], [.rest, .rest]], "\(looks)")
        #expect(hands == [.pointingHand, .pointingHand])
        #expect(styles.0 == .outlined && styles.1 == .green)
        #expect(keys.0.isEmpty && keys.1.isEmpty)
        #expect(whileWaiting?.0 == false && whileWaiting?.1 == true && whileWaiting?.2 == .arrow, "\(String(describing: whileWaiting)) pending \(String(describing: pendingAction))")
        #expect(reading.0 == .button && reading.1 == VerificationCopy.match)
    }

    /// A toast's departure waits while the pointer is over it (C70): the clock's 2.5 s passing under the pointer does not
    /// take it away, and once the pointer leaves it stays a whole 2.5 s more and then goes. The pointer over the card
    /// beside the toast holds nothing.
    @Test func toastWaitsWhileThePointerIsOverIt() throws {
        // Arrange
        let host = FlippedFormDocumentView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = Self.window(holding: host)
        var departures: [(Duration, () -> Void, cancelled: Bool)] = []
        let presenter = ToastPresenter(
            host: host,
            schedule: { duration, fire in
                let index = departures.count
                departures.append((duration, fire, false))
                return ToastDeparture { departures[index].cancelled = true }
            }, announce: { _ in })
        presenter.show(.linkCopied, bottomInset: 60, options: .standard)
        let toast = try #require(presenter.showing)
        let pointer = PointerPath(window: window)

        // Act
        pointer.move(to: CGPoint(x: 20, y: 20))
        let besideHeld = departures.map(\.cancelled)
        pointer.move(to: Self.middle(of: toast))
        let overToast = (departures.map(\.cancelled), toast.isHovered)
        departures[0].1()
        let afterFirstDeparture = presenter.showing
        pointer.move(to: CGPoint(x: 20, y: 20))
        let afterLeaving = departures.map { ($0.0, $0.cancelled) }
        departures.last?.1()
        let afterSecond = presenter.showing
        window.close()

        // Assert
        #expect(besideHeld == [false])
        #expect(overToast.0 == [true] && overToast.1)
        #expect(afterFirstDeparture === toast)
        #expect(afterLeaving.count == 2 && afterLeaving[1].0 == ToastView.onScreen && !afterLeaving[1].1)
        #expect(afterSecond == nil)
    }

    /// The delete modal over a window (C68, `states/046`): ✕ shows a `rowHover` plate, Cancel keeps its fill as Slack's
    /// outlined button does and Delete darkens, each only while the pointer is over it and with the hand; everything goes back when
    /// the pointer leaves; a button of the window behind the scrim neither lights nor shows the hand. Delete opens with
    /// Slack's focus ring and the keyboard, as in Slack, and loses the ring when the keyboard moves to Cancel.
    @Test(arguments: PointerPath.Order.allCases)
    func deleteModalLightsOnlyItsButtonUnderThePointer(order: PointerPath.Order) throws {
        // Arrange
        let content = FlippedFormDocumentView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = content
        let behind = FormButton(title: "Behind", style: .outlined)
        behind.frame = CGRect(x: 20, y: 20, width: 100, height: 28)
        content.addSubview(behind)
        let modal = try #require(
            DeleteMessageModal.show(MessagePreview(sender: "Ada", senderID: "@ada:example.org", time: "9:41 AM", text: "Hello"), in: window) { _ in })
        let card = modal.card
        content.layoutSubtreeIfNeeded()
        let pointer = PointerPath(window: window, order: order)
        let outside = Self.middle(of: behind)
        let ringAtOpen = (card.deleteButton.showsSlackFocus, window.firstResponder === card.deleteButton)

        // Act
        let rest = try [card.cancelButton, card.deleteButton].map(Self.face)
        var states: [[Bool]] = []
        var faces: [[[CGFloat]]] = []
        for target in [card.closeButton, card.cancelButton, card.deleteButton, nil] as [NSButton?] {
            pointer.move(to: target.map(Self.middle) ?? outside)
            states.append([card.closeButton.isHovered, card.cancelButton.isHovered, card.deleteButton.isHovered, behind.isHovered])
            faces.append(try [card.cancelButton, card.deleteButton].map(Self.face))
        }
        let plate = { (state: ContentButtonState) in ContentButtonLook.fill(of: .plain, in: state, appearance: DesignAppearance(card.effectiveAppearance))?.cgColor }
        pointer.move(to: Self.middle(of: card.closeButton))
        let closePlate = card.closeButton.layer?.backgroundColor == plate(.hovered)
        pointer.move(to: outside)
        let closeAfter = card.closeButton.layer?.backgroundColor == plate(.rest)
        let hands = [card.closeButton.pointerHand, card.cancelButton.pointerHand, card.deleteButton.pointerHand].enumerated().map { index, hand in
            hand.shape(at: Self.middle(of: [card.closeButton, card.cancelButton, card.deleteButton][index]))
        }
        let behindHand = behind.pointerHand.shape(at: outside)
        window.makeFirstResponder(card.cancelButton)
        let ringAfterTab = card.deleteButton.showsSlackFocus
        modal.close(confirmed: false)
        window.close()

        // Assert
        #expect(ringAtOpen.0 && ringAtOpen.1)
        #expect(
            states == [
                [true, false, false, false], [false, true, false, false], [false, false, true, false], [false, false, false, false],
            ], "\(states)")
        #expect(faces[0] == rest)
        #expect(faces[1] == rest, "Cancel hovered: \(faces[1]) against \(rest)")
        #expect(faces[2][0] == rest[0] && Self.lightness(faces[2][1]) < Self.lightness(rest[1]), "Delete hovered: \(faces[2]) against \(rest)")
        #expect(faces[3] == rest)
        #expect(closePlate && closeAfter)
        #expect(hands == [.pointingHand, .pointingHand, .pointingHand], "\(hands)")
        #expect(behindHand == .arrow)
        #expect(!ringAfterTab)
        #expect(card.cancelButton.focusRingType != .none && card.deleteButton.focusRingType == .none)
    }

    // MARK: - Helpers

    /// The verification of the scenarios at its comparison of emoji.
    static var comparing: VerificationPhase {
        let agreement = SasAgreement(side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji, .decimal], canonicalStart: [])
        let point = try! Curve25519PublicKey(validating: [9] + Array(repeating: 0, count: 31))
        let codes = SasCodes(emoji: SasEmojiCode(bytes: [0, 1, 2, 3, 4, 5]), decimals: SasDecimalCode(bytes: [1, 2, 3, 4, 5]))
        return .sasComparing(SasDisplay(agreement: agreement, theirKey: point, codes: codes, earlyMac: nil))
    }

    /// `window` laid out at its content's fitting size, never shown, drawing in sRGB.
    static func laidOut<Window: NSWindow>(_ window: Window) -> Window {
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: .aqua)
        if let content = window.contentView {
            content.layoutSubtreeIfNeeded()
            let size = content.fittingSize
            if size.width > 0, size.height > 0 {
                window.setContentSize(size)
            }
        }
        window.layoutIfNeeded()
        return window
    }

    /// A borderless window holding `view` at its frame, 20 pt in, never shown.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: view.frame.width + 40, height: view.frame.height + 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: .aqua)
        view.setFrameOrigin(CGPoint(x: 20, y: 20))
        window.contentView?.addSubview(view)
        window.layoutIfNeeded()
        return window
    }

    /// The middle of `view`, in its window's coordinates.
    static func middle(of view: NSView) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// The state a form button's fill shows, read from the layer that draws it (the fill under Slack's focus ring while
    /// it shows, else the button's own layer); nil when it is none of its style's.
    static func look(of button: FormButton) -> ContentButtonState? {
        let drawn =
            button.drawsFocusRing
            ? button.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first { !$0.isHidden && $0.fillColor != nil && !($0 is ComponentInsideEdgeLayer) && !($0 is ComponentFocusHaloLayer) }?.fillColor
            : button.layer?.backgroundColor
        let appearance = DesignAppearance(button.effectiveAppearance)
        return ContentButtonState.allCases.first { ContentButtonLook.fill(of: button.style, in: $0, appearance: appearance)?.cgColor == drawn }
    }

    /// The colour a modal button draws 6 pt in from its leading edge, half way down (its fill, clear of its title and
    /// edge), in sRGB, 0 to 255.
    static func face(of button: NSButton) throws -> [CGFloat] {
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / button.bounds.width
        let colour = try #require(rep.colorAt(x: Int(6 * scale), y: Int(button.bounds.height / 2 * scale))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent].map { ($0 * 255).rounded() }
    }

    /// A colour's lightness: the sum of its channels.
    static func lightness(_ colour: [CGFloat]) -> CGFloat {
        colour.prefix(3).reduce(0, +)
    }

    /// Every view under `root`, itself included.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants(of:))
    }

    /// Where a control's focus ring mask fills, drawn 4 times its size: its centre, and a point 1 pt in from its top
    /// leading corner (outside a circle's or a pill's curve).
    static func focusMask(of control: NSView) throws -> (centre: Bool, corner: Bool) {
        let scale: CGFloat = 4
        let size = control.focusRingMaskBounds.size
        let canvas = FocusMaskCanvas(control: control, scale: scale)
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let pixelScale = CGFloat(rep.pixelsWide) / canvas.bounds.width
        let filled = { (point: CGPoint) in (rep.colorAt(x: Int(point.x * pixelScale), y: Int(point.y * pixelScale))?.alphaComponent ?? 0) > 0.5 }
        return (filled(CGPoint(x: size.width * scale / 2, y: size.height * scale / 2)), filled(CGPoint(x: 4, y: 4)))
    }
}

/// A canvas that draws a control's focus ring mask `scale` times its size, in black.
private final class FocusMaskCanvas: NSView {
    let control: NSView
    let scale: CGFloat

    init(control: NSView, scale: CGFloat) {
        self.control = control
        self.scale = scale
        let size = control.focusRingMaskBounds.size
        super.init(frame: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        transform.concat()
        NSColor.black.setFill()
        control.drawFocusRingMask()
    }
}
