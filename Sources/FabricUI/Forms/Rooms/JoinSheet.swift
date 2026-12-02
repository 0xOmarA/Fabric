package import AppKit

/// What a link's join sheet quotes (DESIGN.md 3.15.5): the room's name, address and joined member count when known, and
/// the account the request goes from when more than one is signed in.
nonisolated package struct JoinSheetRoom: Sendable, Equatable {
    /// The room's ID, which colours its monogram.
    package let id: String
    /// The room's name, nil when it has none.
    package let name: String?
    /// The room's address, when known.
    package let address: String?
    /// The joined member count, when known.
    package let memberCount: Int?
    /// The account the request goes from, named only while several are signed in.
    package let account: String?

    /// A room of its parts.
    package init(id: String, name: String?, address: String?, memberCount: Int?, account: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.memberCount = memberCount
        self.account = account
    }

    /// The card's second line, "#climbing:example.org · 212 members"; nil with neither fact, and then no card shows.
    package var detail: String? {
        let parts = [address, memberCount.map(FormsCopy.members)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// A link's join sheet (DESIGN.md 3.15.5, [S30], Slack's confirm template `states/046`): 440 pt, the question as the
/// title with the close ×, the room quoted in a bordered card (a 32 pt avatar, the name in 15 pt Bold, the address and
/// member count in 13 pt `metaText`), the sentences, on the Ask to join sheet the request field, then Cancel outlined
/// and Join or Ask to Join in `primaryGreen`. Nothing is destructive.
///
/// ```swift
/// let sheet = JoinSheetController(room: room, asking: true) { message in knock(message) }
/// ```
package final class JoinSheetController: FormSheetController {
    /// The room quoted.
    package let room: JoinSheetRoom
    /// Whether the sheet asks to join (a knock) rather than joins.
    package let asking: Bool
    /// Sends the join, or the knock with its message.
    private let confirm: (String) -> Void
    /// The request field of the Ask to join sheet.
    package private(set) var messageBox: FormTextBox?

    /// A sheet joining (or, when `asking`, asking to join) `room`, which `confirm` carries out.
    package init(room: JoinSheetRoom, asking: Bool, confirm: @escaping (String) -> Void) {
        self.room = room
        self.asking = asking
        self.confirm = confirm
        super.init()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the sheet.
    override package func viewDidLoad() {
        super.viewDidLoad()
        onCancel = { [weak self] in self?.hostWindow?.close() }
        var body: [NSView] = []
        if let card = Self.card(room) {
            body.append(card)
        }
        if room.name?.isEmpty != false, room.address?.isEmpty != false {
            let identity = FormKit.label(room.id, font: FormKit.metaFont, ink: .bodyText, lines: 0)
            identity.lineBreakMode = .byCharWrapping
            identity.isSelectable = true
            body.append(FormKit.labelled("Room ID", identity))
        }
        var sentences: [String] = []
        if let account = room.account {
            sentences.append(asking ? "You're asking as \(account)." : "You're joining as \(account).")
        }
        if asking {
            sentences.append(FormsCopy.askSentence)
        }
        if !sentences.isEmpty {
            body.append(FormKit.label(sentences.joined(separator: " "), font: FormKit.bodyFont, ink: .metaText, lines: 3))
        }
        var first: NSView?
        if asking {
            let box = FormTextBox(placeholder: FormsCopy.requestPlaceholder, lines: 2)
            box.onReturn = { [weak self] in self?.confirmPressed() }
            messageBox = box
            first = box.field
            body.append(box)
        }
        let cancel = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        let join = FormKit.dialogButton(asking ? FormsCopy.askToJoin : FormsCopy.join, style: .green)
        join.target = self
        join.action = #selector(confirmPressed)
        join.keyEquivalent = "\r"
        // The fallback title accompanies the selectable identity above.
        let named = RoomListText.unjoinedName(room.name, address: room.address)
        let title = asking ? FormsCopy.askTitle(named) : FormsCopy.joinTitle(named)
        show(FormSheetView(width: 440, title: title, body: body, buttons: [cancel, join]), firstResponder: first)
    }

    /// The bordered card quoting the room, nil with neither its address nor its member count.
    private static func card(_ room: JoinSheetRoom) -> NSView? {
        guard let detail = room.detail else {
            return nil
        }
        let card = FormSurfaceView(fill: .cardBackground, edge: .hairline, radius: 12)
        let avatar = AvatarView(side: 32, surface: .card)
        avatar.show(.roomMonogram(roomID: room.id, name: room.name ?? room.address))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let name = FormKit.label(RoomListText.unjoinedName(room.name, address: room.address), font: FabricFont.font(size: 15, weight: .bold, design: .standard), ink: .bodyText)
        let line = FormKit.label(detail, font: FormKit.metaFont, ink: .metaText)
        let text = FormKit.column([name, line], spacing: 2)
        card.addSubview(avatar)
        card.addSubview(text)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 32),
            avatar.heightAnchor.constraint(equalToConstant: 32),
            avatar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            avatar.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -16),
            text.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            text.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel([RoomListText.unjoinedName(room.name, address: room.address), room.address, room.memberCount.map(FormsCopy.members)].compactMap { $0 }.joined(separator: ", "))
        return card
    }

    /// Cancel was pressed: the preview and its bar stay.
    @objc private func cancelPressed() {
        cancel()
    }

    /// Join or Ask to Join was pressed.
    @objc private func confirmPressed() {
        confirm(messageBox?.text ?? "")
        cancel()
    }
}
