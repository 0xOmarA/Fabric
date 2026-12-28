internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricPresentation
internal import FabricRichText
internal import FabricRuntime
internal import FabricSync

/// The `compose` control line: a draft typed into the production composer (`ComposerModel`, ES 1.8.6) of a room and
/// sent with Return, so the event content, its relation and the recent-emoji record are built exactly as the window
/// builds them; the send goes through a `SendSubmitter` over the account's inbox, as the window's does.
///
/// ```
/// {"cmd": "compose", "args": {"account": "…", "room": "!r", "text": "hi 👋"}}
/// {"cmd": "compose", "args": {"account": "…", "room": "!r", "text": "yes", "replyTo": "$e"}}
/// {"cmd": "compose", "args": {"account": "…", "room": "!r", "text": "in the thread", "thread": "$root"}}
/// {"cmd": "compose", "args": {"account": "…", "room": "!r", "text": "fixed", "edit": "$own"}}
/// ```
extension HostController {
    /// Sends `text` through a composer of `room` in the mode the arguments name; answers the composer's outcome.
    func compose(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "compose")
        let room = try arguments.required(RoomId.self, "room", of: "compose")
        let text = try arguments.required(String.self, "text", of: "compose")
        let thread = try arguments.optional(EventId.self, "thread", of: "compose")
        let timeline = thread.map { ThreadSelection.thread(root: $0) } ?? .main
        let mode: ComposerMode
        if let edited = try arguments.optional(EventId.self, "edit", of: "compose") {
            mode = .edit(edited, mentions: DocumentMentions(users: [], room: .absent))
        } else if let reply = try arguments.optional(EventId.self, "replyTo", of: "compose") {
            mode = .reply(to: reply, timeline)
        } else if let thread {
            mode = .thread(root: thread)
        } else {
            mode = .new
        }
        await ensureSealingKey(of: account)
        let own = try await ownDevice(of: account)
        guard case .submitter(let submitter) = await runtime.accounts.submitter(for: account) else {
            throw .hostFailure("the account's inbox could not be opened")
        }
        let fallback: any ThreadFallbackReading =
            switch await runtime.accounts.readers(for: account) {
            case .readers(let readers): StoredThreadFallback(readers: readers)
            case .unavailable: RootThreadFallback()
            }
        let sends = SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions())
        let composer = HostComposerSetup(room: room, own: own.user, timeline: timeline, mode: mode, fallback: fallback)
        return ["outcome": .string(await HostComposer.send(text, with: composer, through: sends))]
    }
}

/// What the `compose` line's composer is built from: the room, the account's user, the timeline it writes in, the mode
/// of this one send and where thread fallbacks are read.
struct HostComposerSetup: Sendable {
    let room: RoomId
    /// The account's user.
    let own: UserId
    /// The timeline the composer belongs to.
    let timeline: ThreadSelection
    /// The mode of the send.
    let mode: ComposerMode
    /// Where a thread message's fallback is read.
    let fallback: any ThreadFallbackReading
}

/// The composer on the main actor, where the window's lives.
@MainActor
enum HostComposer {
    /// Sends one paragraph of `text` through a composer of `setup`; answers `sent` or the outcome's description.
    static func send(_ text: String, with setup: HostComposerSetup, through sends: SendSubmitter) async -> String {
        let composer = ComposerModel(room: setup.room, own: setup.own, timeline: setup.timeline, sender: sends, fallback: setup.fallback)
        composer.setMode(setup.mode)
        switch await composer.send(RichDocument(blocks: [.paragraph([.text(text)])])) {
        case .sent: return "sent"
        case .restored(_, let failure): return "restored: \(failure)"
        case .editTooLarge: return "edit too large"
        case .action(let action): return "action: \(action)"
        case .refused(let refusal): return "refused: \(refusal.command)"
        case .needsFullAccount(let action): return "needsFullAccount: \(action)"
        case .confirmSendAsText(let name): return "confirmSendAsText: \(name)"
        case .busy: return "busy"
        }
    }
}
