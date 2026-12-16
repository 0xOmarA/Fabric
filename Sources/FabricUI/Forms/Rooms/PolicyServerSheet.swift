internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// What the Set Policy Server sheet found for the name typed (DESIGN 3.18.8).
nonisolated package enum PolicyServerCheck: Sendable, Equatable {
    /// Nothing typed yet: nothing under the field, Use Server hidden.
    case waiting
    /// The typed server is being checked: the sheet says so (C-206).
    case checking(server: String)
    /// The text is not a server name: the sheet says what to type (C-206).
    case notAServer
    /// Who has joined the conversation could not be read, so nothing was checked (C-206).
    case membersUnread
    /// The server could not be reached: not the same as offering no policy server (C-206).
    case unreachable(server: String)
    /// No user of the server has joined the conversation: nothing was read, and the sheet says who must join.
    case needsMember(server: String)
    /// The server publishes this Ed25519 key: the key, the line and Use Server show.
    case offered(server: String, key: String)
    /// The server's well-known could not be read or names no key.
    case notOffered(server: String)
}

/// The Set Policy Server sheet (DESIGN 3.18.8, 420 pt): "Server name" over its field; under it what the check found for
/// the name typed (the key in SF Mono with the line saying what the server will do, who must join first, or that the
/// server offers none); Cancel, and Use Server in `primaryGreen` only while the server offers a key. Each change of the
/// name asks `check` again (the newest answer wins); Use Server hands the name to `use`, which saves and closes.
package final class PolicyServerSheet: FormSheetController {
    /// What the check found for the name shown.
    package private(set) var found: PolicyServerCheck = .waiting
    /// Checks a typed name; the window reads the room's members and the server's well-known.
    package var check: (@MainActor (String) async -> PolicyServerCheck)?
    /// Saves the server whose key `found` shows.
    package var use: (@MainActor (String) -> Void)?
    /// The name field.
    private let box = FormTextBox(text: "", placeholder: L10n.roomAdminPolicyPlaceholder())
    /// What shows under the field for what was found.
    private let result = FormKit.column([], spacing: 6)
    /// Use Server, shown only while the server offers a key.
    private let useButton = FormKit.dialogButton(L10n.roomAdminPolicyUse(), style: .green)
    /// The name typed.
    package private(set) var name = ""
    /// The newest check's number: an older check that ends later is dropped.
    private var attempt = 0
    /// The checks while they run.
    private let checks = ModelTasks(census: .standalone())

    /// Shows the sheet: the field, the result under it and the buttons, built once; a check changes only the result
    /// and whether Use Server shows, so typing never loses the field.
    override package func viewDidLoad() {
        super.viewDidLoad()
        box.onChange = { [weak self] text in self?.changed(text) }
        let cancel = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        useButton.target = self
        useButton.action = #selector(usePressed)
        useButton.keyEquivalent = "\r"
        // Use Server names the room's policy server, which every member's messages then go through.
        useButton.refusesFirstClick = true
        useButton.isHidden = true
        let sheet = FormSheetView(
            width: 420, title: L10n.roomAdminPolicySetQuestion(), body: [FormKit.labelled(L10n.roomAdminPolicyServerName(), box), result],
            buttons: [cancel, useButton])
        show(sheet, firstResponder: box.field)
    }

    /// The room's members changed: while the check found that someone from the typed server must join, the name is
    /// checked again, so the key is read once a user of that server joined, without the person typing it again.
    package func membersChanged() {
        guard case .needsMember = found else {
            return
        }
        changed(name)
    }

    /// Waits for the running check, when one runs.
    package func checked() async {
        await checks.settled()
    }

    /// Types `text` into the name field, as a person does (a test's way in).
    package func type(_ text: String) {
        box.field.stringValue = text
        changed(text)
    }

    /// Use Server, as its button does (a test's way in); nothing unless the server offers a key.
    package func pressUse() {
        usePressed()
    }

    /// Whether Use Server shows.
    package var offersUse: Bool {
        !useButton.isHidden
    }

    /// The words under the field.
    package var resultWords: [String] {
        result.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
    }

    /// The name changed: what was found is cleared and the new name is checked.
    private func changed(_ text: String) {
        name = text
        attempt += 1
        let number = attempt
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        checks.cancelAll()
        guard !typed.isEmpty, let check else {
            display(.waiting)
            return
        }
        display(.checking(server: typed))
        checks.spawn { [weak self] in
            let answer = await check(typed)
            guard let self, self.attempt == number else {
                return
            }
            self.display(answer)
        }
    }

    /// Shows `answer` under the field, and Use Server only for a server that offers a key.
    private func display(_ answer: PolicyServerCheck) {
        found = answer
        result.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var lines: [NSTextField] = []
        switch answer {
        case .waiting:
            break
        case .checking(let server):
            lines.append(FormKit.label(L10n.roomAdminPolicyChecking(server: server), font: FormKit.metaFont, ink: .metaText, lines: 2))
        case .notAServer:
            lines.append(FormKit.label(L10n.roomAdminPolicyNotAServer(), font: FormKit.metaFont, ink: .inputError, lines: 2))
        case .membersUnread:
            lines.append(FormKit.label(L10n.roomAdminPolicyMembersUnread(), font: FormKit.metaFont, ink: .metaText, lines: 2))
        case .unreachable(let server):
            lines.append(FormKit.label(L10n.roomAdminPolicyUnreachable(server: server), font: FormKit.metaFont, ink: .metaText, lines: 2))
        case .needsMember(let server):
            lines.append(FormKit.label(L10n.roomAdminPolicyNeedsMember(server: server), font: FormKit.metaFont, ink: .metaText, lines: 2))
        case .offered(let server, let key):
            lines.append(FormKit.label(key, font: FabricFont.font(size: 12, weight: .regular, design: .monospaced), ink: .metaText, lines: 2))
            lines.append(FormKit.label(L10n.roomAdminPolicyWillCheck(server: server), font: FormKit.metaFont, ink: .metaText, lines: 3))
        case .notOffered(let server):
            lines.append(FormKit.label(L10n.roomAdminPolicyNotOffered(server: server), font: FormKit.metaFont, ink: .metaText, lines: 2))
        }
        lines.forEach(result.addArrangedSubview)
        switch answer {
        case .membersUnread, .unreachable:
            let retry = FormKit.dialogButton(FormsCopy.tryAgain, style: .outlined)
            retry.target = self
            retry.action = #selector(retryPressed)
            result.addArrangedSubview(retry)
        default:
            break
        }
        if case .offered = answer {
            useButton.isHidden = false
        } else {
            useButton.isHidden = true
        }
    }

    /// Keeps the typed server and returns focus to it when the retry control disappears.
    @objc private func retryPressed() {
        FormKit.window(of: box.field)?.makeFirstResponder(box.field)
        changed(name)
    }

    /// Cancel was pressed.
    @objc private func cancelPressed() {
        cancel()
    }

    /// Use Server was pressed: the server is saved and the sheet closes.
    @objc private func usePressed() {
        guard case .offered(let server, _) = found else {
            return
        }
        use?(server)
        cancel()
    }
}
