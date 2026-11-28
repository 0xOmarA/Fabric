package import FabricComponents
internal import AppKit
internal import FabricStrings
package import Foundation
package import SwiftUI

/// The sentences of Settings › Agents (3.24.13).
nonisolated package enum AgentsCopy {
    /// Agent access.
    package static let agentAccess = "Agent access"
    /// The checkbox.
    package static let letApps = "Let apps on this Mac use Fabric"
    /// Its help.
    package static let letAppsHelp =
        "Apps you approve can read your conversations and, if you allow it, send messages as you, also while Fabric is closed. Messages they read leave this Mac."
    /// The line under the checkbox while access is off.
    package static let turnOn = "Turn on agent access to let apps connect."
    /// Set up.
    package static let setUp = "Set up"
    /// The set-up targets, in the pop-up's order: each command-line agent's one command, then the entry for its own
    /// configuration file, and last the bare helper for any other app.
    package static let targets = [
        "Claude Code", "Claude Code with live events", "Claude Desktop", "Codex", "Codex config.toml", "OpenCode",
        "OpenCode config file", "Other app",
    ]
    /// Copy Setup.
    package static let copySetup = "Copy Setup"
    /// Apps.
    package static let apps = "Apps"
    /// The empty card.
    package static let noApps = "No apps connected. Copy Setup gives you a command to run in Terminal or configuration to paste into the app's settings."
    /// The card when the apps could not be read.
    package static let appsUnreadable = "Fabric couldn't read the apps that use it."
    /// The line under the checkbox when the preference could not be read.
    package static let accessUnreadable = "Fabric couldn't read whether agent access is on."
    /// The line under the checkbox when a change could not be kept.
    package static let accessFailed = "Fabric couldn't change agent access."
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// The card while the apps are read.
    package static let appsReading = "Reading the apps that use Fabric…"
    /// A pending request's status.
    package static let waiting = "Waiting for you"
    /// A damaged request's name.
    package static let damagedRequest = "Damaged request"
    /// A damaged request's status.
    package static let damagedRequestStatus = "Fabric can't tell which app sent this request."
    /// An approved app that may read.
    package static let canRead = "Can read"
    /// An approved app that may read and send.
    package static let canReadAndSend = "Can read and send"
    /// A refused app.
    package static let notAllowed = "Not allowed"
    /// An app whose approval does not verify.
    package static let approvalDamaged = "Approval damaged"
    /// An approved app that holds no grant in effect.
    package static let noAccess = "No access"
    /// An approved app whose grants cannot be checked while an account's key cannot be read.
    package static let cantCheck = "Can't check now"
    /// The line under the card when a notice's request is no longer waiting.
    package static let requestGone = "This request is no longer waiting."
    /// The approval card's access pop-up (AA 4.5).
    package static let access = "Access"
    /// The access pop-up's items, Read Only first.
    package static let scopes = ["Read Only", "Read and Send"]
    /// The line under the card when a request waits but no agent of this build has published its catalog, so Fabric
    /// cannot say what the app would be allowed to do and offers no approval (AA 4.3).
    package static let agentNotStarted = "Fabric's agent hasn't started yet."
    /// The encrypted-conversations option, on by default (AA 4.2).
    package static let includeEncrypted = "Include encrypted conversations"
    /// The confirmation before a first message to someone new (AA 4.2), shown under Read and Send.
    package static let askNewPeople = "Ask before messaging someone new"
    /// The confirmation before a room or a chat is created (AA 4.2), shown under Read and Send.
    package static let askCreating = "Ask before creating conversations"
    /// The confirmation before a join (AA 4.2), shown under Read and Send.
    package static let askJoining = "Ask before joining conversations"
    /// The confirmation before an invitation is accepted or declined (AA 4.2), shown under Read and Send.
    package static let askInvitations = "Ask before answering invitations"
    /// The confirmation before a conversation is renamed (AA 4.2), shown under Read and Send.
    package static let askRenaming = "Ask before renaming conversations"
    /// The confirmation before the display name changes (AA 4.2), shown under Read and Send.
    package static let askDisplayName = "Ask before changing your display name"
    /// What the ask options mean, under them.
    package static let asksHelp = "Each is something other people see. While one is on, the app waits until you allow it in Fabric."
    /// The Claude Code channel's option (AA 4.2, 8.7), off by default and shown only for Claude Code.
    package static let pushEvents = "Push events into Claude Code sessions"
    /// What the channel option needs and when it takes effect (AA 3.9, 16).
    package static let pushEventsHelp =
        "Claude Code shows them only when it was started with the live-events entry and its channel flag; a change takes effect at once in such a session."
    /// The channel's names-and-text option (AA 4.2, 8.7), off by default; it needs the previous one.
    package static let pushNames = "Include names and message text in pushes"
    /// The confirmation before a file from this Mac is sent (AA 4.2, 7.7), on by default and shown only while the
    /// running agent's catalog offers a tool that takes files at the chosen scope.
    package static let askFiles = "Ask before sending files from this Mac"
    /// An approved app whose grants have not consented to a class the running agent's catalog now offers (AA 4.2 "No
    /// silent widening"): those tools are withheld until the user reviews them.
    package static let newAbilities = "New abilities to review"
    /// The acknowledgement a host warning needs before Allow (AA 4.5).
    package static let understand = "I understand"
    /// The footnote every approval shows (AA 4.5).
    package static let approvalFootnote =
        "Messages this app reads, including encrypted ones, are sent to the app and the AI service it uses, and may be stored there. Anything people write in your conversations can try to steer it."
    /// The default button, also Escape (AA 4.5).
    package static let dontAllow = "Don't Allow"
    /// Grants the access chosen.
    package static let allow = "Allow"
    /// The one progress sentence while recording a consent decision.
    package static let approvalSaving = "Saving your answer…"
    /// The answer could not be written.
    package static let approvalFailed = "Fabric couldn't save your answer. Try again."

    /// Opens the selected request's approval sheet.
    package static let review = "Review\u{2026}"

    /// The selected app's signer row (DESIGN.md 3.24.13).
    package static var signedBy: String { L10n.agentsSignedBy() }
    /// The selected app's accounts row.
    package static var accounts: String { L10n.agentsAccounts() }
    /// The selected app's approval time row.
    package static var approved: String { L10n.agentsApproved() }
    /// The selected app's last-used row.
    package static var lastUsed: String { L10n.agentsLastUsed() }
    /// Last used for an app that has done nothing yet.
    package static var notUsedYet: String { L10n.agentsNotUsedYet() }
    /// A time Fabric does not know.
    package static var timeNotKnown: String { L10n.agentsTimeNotKnown() }
    /// The selected app's activity row.
    package static var activity: String { L10n.agentsActivity() }
    /// Opens the activity sheet.
    package static var showActivity: String { L10n.agentsShowActivity() }
    /// Takes an app's access away, after the alert.
    package static var remove: String { L10n.agentsRemove() }
    /// The removal alert's message.
    package static var removeMessage: String { L10n.agentsRemoveMessage() }
    /// The removal alert's destructive button.
    package static var removeConfirm: String { L10n.agentsRemoveConfirm() }
    /// The alerts' Cancel.
    package static var cancel: String { L10n.agentsCancel() }
    /// The Forget section.
    package static var forget: String { L10n.agentsForget() }
    /// Forgets every app, after the alert.
    package static var forgetAll: String { L10n.agentsForgetAll() }
    /// The forget alert's title.
    package static var forgetAllTitle: String { L10n.agentsForgetAllTitle() }
    /// The forget alert's message.
    package static var forgetAllMessage: String { L10n.agentsForgetAllMessage() }
    /// The forget alert's destructive button.
    package static var forgetAllConfirm: String { L10n.agentsForgetAllConfirm() }
    /// Clears the activity log, after the alert.
    package static var clearHistory: String { L10n.agentsClearHistory() }
    /// The clear alert's title.
    package static var clearTitle: String { L10n.agentsClearTitle() }
    /// The clear alert's message.
    package static var clearMessage: String { L10n.agentsClearMessage() }
    /// The clear alert's destructive button.
    package static var clearConfirm: String { L10n.agentsClearConfirm() }
    /// A change to an app's access, a removal, a clear or a forget could not be written.
    package static var changeFailed: String { L10n.agentsChangeFailed() }

    /// The removal alert's title, naming the app.
    package static func removeTitle(_ name: String) -> String {
        L10n.agentsRemoveTitle(client: name)
    }

    /// The selected app's signer: a developer's team and the code's identifier.
    package static func signer(team: String, identifier: String) -> String {
        L10n.agentsSignerTeam(team: team, identifier: identifier)
    }

    /// The signer of code that is part of macOS.
    package static func signer(macOS identifier: String) -> String {
        L10n.agentsSignerMacOS(identifier: identifier)
    }

    /// The signer of an unsigned program, with its path.
    package static func signer(unsigned path: String) -> String {
        L10n.agentsSignerUnsigned(path: path)
    }

    /// The value of an app's Last used row: its time, "Not used yet" before its first action, or "Couldn't read" when the
    /// activity log could not be read.
    package static func lastUse(of detail: AgentAppDetail, locale: Locale) -> String {
        if detail.lastUsedUnreadable {
            return AgentActivityCopy.couldNotRead
        }
        return detail.lastUsed.map { time($0, locale: locale) } ?? notUsedYet
    }

    /// A time of the pane or the activity sheet, in the person's locale and this Mac's time zone.
    package static func time(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: .current))
    }

    /// The approval's title (AA 4.5), naming the measured app.
    package static func approvalTitle(_ name: String) -> String {
        "Allow \u{201C}\(name)\u{201D} to use Fabric?"
    }

    /// The request's code, matching the client's message (AA 4.5).
    package static func requestLine(_ code: String) -> String {
        "Request \(code)"
    }

    /// What VoiceOver reads for an app's row in the card: its name, then its status.
    package static func rowLabel(_ app: AgentAppRow) -> String {
        guard let origin = app.origin else {
            return "\(app.name), \(app.status)"
        }
        return "\(app.name), \(origin), \(app.status)"
    }

    /// An unsigned app's origin line: the name it calls itself, when it gave one, and where it lives.
    package static func origin(declared: String?, path: String) -> String {
        guard let declared else {
            return path
        }
        return "Calls itself \u{201C}\(declared)\u{201D} \u{00B7} \(path)"
    }

    /// The help line naming the helper.
    package static func uses(_ path: String) -> String {
        "Uses \(path)"
    }

    /// The setup Copy Setup copies for the target at `index` of `targets` (agent access 3.9), with this bundle's helper.
    package static func setup(target index: Int, helperPath: String) -> String {
        switch index {
        case 0: "claude mcp add --scope user fabric -- \"\(helperPath)\""
        case 1: "claude mcp add --scope user fabric-live -- \"\(helperPath)\" --claude-channel"
        case 2: "{\"mcpServers\": {\"fabric\": {\"command\": \"\(helperPath)\"}}}"
        case 3: "codex mcp add fabric -- \"\(helperPath)\""
        case 4: "[mcp_servers.fabric]\ncommand = \"\(helperPath)\""
        case 5: "opencode mcp add fabric --global -- \"\(helperPath)\""
        case 6: "{\"mcp\": {\"servers\": {\"fabric\": {\"type\": \"local\", \"command\": [\"\(helperPath)\"]}}}}"
        default: helperPath
        }
    }
}

/// An app in the Agents pane's card (3.24.13): its name and its status line, and for a pending request its code.
nonisolated package struct AgentAppRow: Sendable, Hashable {
    /// What identifies the row in the card: the client's key or a request's code.
    package let id: String
    /// The app's name, as Fabric measured it.
    package let name: String
    /// Its status line.
    package let status: String
    /// A pending request's code ("K7Q-42F").
    package let request: String?
    /// What tells this app from another of the same name, for unsigned code, which has no name of its own: the name it
    /// calls itself and where it lives ("Calls itself “mcp” · ~/tools/venv/bin/python3"); `nil` for an app with a name.
    package let origin: String?
    /// Whether the app's grants have not consented to a class the running agent's catalog offers now, so Review… on
    /// it extends its consent ("New abilities to review", AA 4.2).
    package let newAbilities: Bool
    /// What the selected app's section shows of an app the person decided on; `nil` for a request or a damaged one.
    package let detail: AgentAppDetail?

    /// A row of its parts.
    package init(
        id: String, name: String, status: String, request: String? = nil, newAbilities: Bool = false, detail: AgentAppDetail? = nil,
        origin: String? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.request = request
        self.origin = origin
        self.newAbilities = newAbilities
        self.detail = detail
    }

    /// What Review… does on this row once it is chosen: a pending request's approval sheet, or an approved app's review
    /// of new abilities; `nil` for a row with nothing to review (a decided app, a damaged request).
    package var review: AgentsAction? {
        if let request {
            return .review(request)
        }
        return newAbilities ? .reviewAbilities(id) : nil
    }
}

/// What an approved Claude Code app is pushed on its channel (AA 4.2, 8.7), as the selected app's two push options show
/// it.
nonisolated package enum AgentPushes: Sendable, Hashable {
    /// Nothing ("Push events into Claude Code sessions" off).
    case off
    /// Fabric's lines and identifiers only.
    case referencesOnly
    /// With "Include names and message text in pushes".
    case withNamesAndText
}

/// One kind of action an app with Read and Send asks the person about first (AA 4.2): each is something other people
/// see, and each is on unless the person turns it off for that app.
nonisolated package enum AgentAsk: String, Sendable, Hashable, CaseIterable {
    /// Messaging a person the person has no chat with.
    case newPeople
    /// Creating a room or a chat.
    case creating
    /// Joining a conversation.
    case joining
    /// Accepting or declining an invitation.
    case invitations
    /// Renaming a conversation.
    case renaming
    /// Changing the person's display name.
    case displayName

    /// The checkbox's title.
    package var title: String {
        switch self {
        case .newPeople: AgentsCopy.askNewPeople
        case .creating: AgentsCopy.askCreating
        case .joining: AgentsCopy.askJoining
        case .invitations: AgentsCopy.askInvitations
        case .renaming: AgentsCopy.askRenaming
        case .displayName: AgentsCopy.askDisplayName
        }
    }
}

/// The access an approved app holds, as the selected app's Access pop-up shows it (AA 4.2).
nonisolated package enum AgentScope: Sendable, Hashable {
    /// Read Only.
    case readOnly
    /// Read and Send.
    case readAndSend
}

/// What the selected app's section says of an app the person decided on (DESIGN.md 3.24.13): who signed it, what it may
/// do and on which accounts, since when, and when it last acted.
nonisolated package struct AgentAppDetail: Sendable, Hashable {
    /// The signer line, from the code Fabric measured.
    package let signer: String
    /// Its access while it holds a verified grant; `nil` for a refused app or one whose grants do not verify, which
    /// shows no Access pop-up.
    package let scope: AgentScope?
    /// The user IDs of the accounts its grants cover.
    package let accounts: [String]
    /// When it was approved, on the account's homeserver clock; `nil` when not known or not approved.
    package let approved: Date?
    /// When it last acted through Fabric; `nil` before its first action, or when that could not be read.
    package let lastUsed: Date?
    /// Whether when it last acted could not be read (the activity log failed): the section says so, never "Not used yet".
    package let lastUsedUnreadable: Bool
    /// What its channel is pushed, for Claude Code holding a verified grant; `nil` for any other app, which shows no
    /// push option (owner decision 15).
    package let pushes: AgentPushes?
    /// The kinds of action it does not ask about first, shown as unticked ask options while it holds Read and Send.
    package let notAsked: Set<AgentAsk>

    /// A detail of its parts.
    package init(
        signer: String, scope: AgentScope?, accounts: [String], approved: Date?, lastUsed: Date?, pushes: AgentPushes? = nil, notAsked: Set<AgentAsk> = [],
        lastUsedUnreadable: Bool = false
    ) {
        self.signer = signer
        self.scope = scope
        self.accounts = accounts
        self.approved = approved
        self.lastUsed = lastUsed
        self.lastUsedUnreadable = lastUsedUnreadable
        self.pushes = pushes
        self.notAsked = notAsked
    }
}

/// A destructive change of Settings › Agents waiting for the person's answer in its alert ([C68]).
nonisolated package enum AgentsConfirmation: Sendable, Hashable {
    /// Remove… on the app with this id (`AgentAppRow.id`) and name.
    case remove(String, name: String)
    /// Clear History… in the activity sheet.
    case clearHistory
    /// Forget All Apps….
    case forgetAll
}

/// Whether agent access is on, as this Mac's preference reads.
nonisolated package enum AgentAccessState: Sendable, Hashable {
    /// Being read.
    case reading
    /// On or off.
    case known(Bool)
    /// The preference could not be read.
    case unreadable
}

/// The apps card's content.
nonisolated package enum AgentAppsState: Sendable, Hashable {
    /// Being read.
    case reading
    /// The apps, pending requests first.
    case listed([AgentAppRow])
    /// The apps could not be read.
    case unreadable
}

/// What the Agents pane shows (3.24.13).
nonisolated package struct AgentsFacts: Sendable, Equatable {
    /// Whether agent access is on.
    package var access: AgentAccessState
    /// Whether the last change of agent access could not be kept (the checkbox shows the stored value).
    package var accessWriteFailed: Bool
    /// The apps.
    package var apps: AgentAppsState
    /// The card's chosen row, by its `AgentAppRow.id`: the request a notice named (a request row's id is its code), or
    /// the row the person chose in the card (AA 4.4 step 7: the pane works without the notice).
    package var selectedRequest: String?
    /// This bundle's helper path, which Copy Setup writes into the set-up.
    package var helperPath: String
    /// The approval sheet shown now (AA 4.5), `nil` while none is.
    package var approval: AgentApproval?
    /// Whether the last answer on the approval sheet could not be written (the sheet stays, saying so).
    package var approvalFailed: Bool
    /// The current approval's decision is being saved.
    package var approvalSaving: Bool = false
    /// The submitted choices remain visible during that write and after its failure.
    package var submittedApproval: AgentApprovalChoice?

    /// Whether the last Review… found the request waiting with no catalog published by the agent, so no approval is
    /// offered (AA 4.3).
    package var agentNotStarted: Bool
    /// The alert shown now, `nil` while none is.
    package var confirming: AgentsConfirmation?
    /// Whether the last scope change, removal, clear or forget could not be written.
    package var changeFailed: Bool
    /// The activity sheet shown now, `nil` while none is.
    package var activity: AgentActivityFacts?
    /// The asks waiting for the person's answer (AA 4.7), oldest first.
    package var steps: [AgentPendingStep]
    /// Whether the last answer to an ask could not be written.
    package var stepAnswerFailed: Bool
    /// Why the last answer to an ask did nothing, when the ask no longer waited (withdrawn, lapsed, answered).
    package var stepAnswerEnded: AgentAskEnded? = nil

    /// Facts of their parts.
    package init(
        access: AgentAccessState, accessWriteFailed: Bool = false, apps: AgentAppsState, selectedRequest: String? = nil, helperPath: String,
        approval: AgentApproval? = nil, approvalFailed: Bool = false, submittedApproval: AgentApprovalChoice? = nil, agentNotStarted: Bool = false, confirming: AgentsConfirmation? = nil,
        changeFailed: Bool = false, activity: AgentActivityFacts? = nil, steps: [AgentPendingStep] = [], stepAnswerFailed: Bool = false
    ) {
        self.steps = steps
        self.stepAnswerFailed = stepAnswerFailed
        self.access = access
        self.accessWriteFailed = accessWriteFailed
        self.apps = apps
        self.selectedRequest = selectedRequest
        self.helperPath = helperPath
        self.approval = approval
        self.approvalFailed = approvalFailed
        self.submittedApproval = submittedApproval
        self.agentNotStarted = agentNotStarted
        self.confirming = confirming
        self.changeFailed = changeFailed
        self.activity = activity
    }

    /// Whether the sections under the checkbox are live: only while access is known to be on.
    package var enabled: Bool {
        access == .known(true)
    }

    /// The number of requests waiting, which the pane list's Agents row counts.
    package var pendingRequests: Int {
        guard case .listed(let rows) = apps else {
            return 0
        }
        return rows.filter { $0.request != nil }.count
    }

    /// The chosen row when it is an app the person decided on, with what its section shows.
    package var chosenApp: (row: AgentAppRow, detail: AgentAppDetail)? {
        guard case .listed(let rows) = apps, let chosen = selectedRequest, let row = rows.first(where: { $0.id == chosen }), let detail = row.detail else {
            return nil
        }
        return (row, detail)
    }

    /// Whether Forget All Apps… has anything to forget: an app or a request is listed.
    package var hasApps: Bool {
        guard case .listed(let rows) = apps else {
            return false
        }
        return !rows.isEmpty
    }
}

/// What the Agents pane's rows do.
nonisolated package enum AgentsAction: Sendable, Hashable {
    /// Turns agent access on or off.
    case enable(Bool)
    /// Reads the preference and the apps again.
    case reread
    /// Copies the set-up of the target at an index of `AgentsCopy.targets`.
    case copySetup(Int)
    /// Chooses the card's row with this id (a request's code, or an app's key), so Review… appears for a row that
    /// has something to review (AA 4.4 step 7).
    case choose(String)
    /// Review…: opens the approval sheet of the pending request with this code (AA 4.5).
    case review(String)
    /// Review… on an approved app showing "New abilities to review" (AA 4.2): opens its approval sheet with the
    /// sentence of the classes the running agent's catalog offers now; the app is named by its key (`AgentAppRow.id`).
    case reviewAbilities(String)
    /// Allow on the approval sheet with this code (`AgentApproval.code`), with what the person chose.
    case allow(String, AgentApprovalChoice)
    /// Don't Allow (also Escape) on the approval sheet with this code.
    case deny(String)
    /// The Access pop-up of the approved app with this id: its grants rewritten at once at that scope (DESIGN.md
    /// 3.24.13: Settings has no Apply; widening needs no new approval because the person makes it here).
    case setScope(String, AgentScope)
    /// The push options of an approved Claude Code app, by its key (AA 4.2, 8.7): every grant it holds pushes so.
    case setPushes(String, AgentPushes)
    /// One ask option of an approved app, by its key (AA 4.2): every grant it holds asks about that kind, or not.
    case setAsk(String, AgentAsk, Bool)
    /// Allow (`allow`) or Don't Allow on the ask with this step id (hex) on the account with this key (AA 4.7).
    case answerStep(String, account: String, allow: Bool)
    /// Shows the alert of a destructive change (Remove…, Clear History…, Forget All Apps…).
    case ask(AgentsConfirmation)
    /// The alert's destructive button: writes the change, only while that alert is the one shown.
    case confirm(AgentsConfirmation)
    /// The alert's Cancel (also Escape): nothing is written.
    case cancelConfirmation
    /// Show Activity…: opens the activity sheet on the app with this id, or on every app.
    case showActivity(String?)
    /// The activity sheet's App pop-up: the app with this id, or every app.
    case filterActivity(String?)
    /// Show More: reads the next older page.
    case moreActivity
    /// The activity sheet's search field: shows only the rows holding these words, reading older pages by itself while
    /// none read so far does (C-278).
    case searchActivity(String)
    /// Done (also Escape) on the activity sheet.
    case closeActivity
    /// Show in Conversation on an activity row: the activity sheet closes and the main window opens that account's
    /// conversation (C-279).
    case showInConversation(AgentActivityPlace)
}

/// The icon an approval sheet draws for the measured app (AA 4.5): the app's own, read from the bundle Fabric measured,
/// for signed and macOS code; the generic executable icon for code with no bundle and always for unsigned code, whose
/// bundle icon is whatever its author chose.
nonisolated package enum AgentAppIcon: Sendable, Hashable {
    /// The icon of the measured bundle at this path.
    case bundle(String)
    /// The generic executable icon.
    case genericExecutable

    /// A program with no bundle, whose icon is the generic executable icon Finder draws for any such program.
    static let plainExecutable = "/bin/sh"

    /// The image at `side` points.
    @MainActor
    package func image(side: CGFloat) -> NSImage {
        let image: NSImage =
            switch self {
            case .bundle(let path): NSWorkspace.shared.icon(forFile: path)
            case .genericExecutable: NSWorkspace.shared.icon(forFile: Self.plainExecutable)
            }
        image.size = NSSize(width: side, height: side)
        return image
    }
}

/// What an approval sheet answers (AA 4.4, 4.2).
nonisolated package enum AgentApprovalSubject: Sendable, Hashable {
    /// A pending request: Allow approves the client.
    case request
    /// An approved app's new abilities: Allow rewrites its grants with consent to what the catalog offers now, and
    /// Don't Allow leaves its grants as they are.
    case newAbilities
}

/// One approval sheet as Fabric draws it (AA 4.5, 4.2; DESIGN.md 3.24.13), a pending request's or an approved app's
/// review of new abilities: every line comes from the client Fabric measured and verified, never from what the client
/// declares about itself.
nonisolated package struct AgentApproval: Sendable, Hashable {
    /// The request's code ("K7Q-42F"), which the client's message names too; for a review of new abilities, the app's
    /// key (`AgentAppRow.id`).
    package let code: String
    /// What the sheet answers.
    package let subject: AgentApprovalSubject
    /// The measured app's icon.
    package let icon: AgentAppIcon
    /// The title: "Allow “Claude Code” to use Fabric?", or Fabric's own for unsigned code.
    package let title: String
    /// The secondary lines under the title, in order: an unsigned program's path, the signer line, the declared name
    /// when it differs.
    package let lines: [String]
    /// The warning for the client's kind, `nil` for an application started by macOS.
    package let warning: String?
    /// Whether Allow waits for "I understand" (every host kind but an application, and every unsigned program).
    package let needsAcknowledgement: Bool
    /// The accounts the request was verified on, one checkbox each.
    package let accounts: [AgentApprovalAccount]
    /// What Read Only lets the app do: one clause per class the running agent's catalog offers there (AA 4.2, 4.5);
    /// `nil` for a catalog that offers nothing at Read Only.
    package let readOnlySentence: String?
    /// What Read and Send lets the app do, generated the same way.
    package let readAndSendSentence: String?
    /// Whether the running agent's catalog offers a tool that takes files from this Mac at Read Only, which shows "Ask
    /// before sending files from this Mac" (AA 4.2, `CatalogSummary.takesFiles(at:)`).
    package let readOnlyTakesFiles: Bool
    /// The same at Read and Send.
    package let readAndSendTakesFiles: Bool
    /// The choice a review of new abilities starts from (the app's grants as they are); `nil` for a request.
    private let reviewedChoice: AgentApprovalChoice?

    /// An approval of its parts; a review of new abilities passes the choice its sheet starts from.
    package init(
        code: String, subject: AgentApprovalSubject = .request, icon: AgentAppIcon = .genericExecutable, title: String, lines: [String], warning: String?,
        needsAcknowledgement: Bool, accounts: [AgentApprovalAccount], readOnlySentence: String?, readAndSendSentence: String?,
        readOnlyTakesFiles: Bool = false, readAndSendTakesFiles: Bool = false, reviewing: AgentApprovalChoice? = nil
    ) {
        self.code = code
        self.subject = subject
        self.icon = icon
        self.title = title
        self.lines = lines
        self.warning = warning
        self.needsAcknowledgement = needsAcknowledgement
        self.accounts = accounts
        self.readOnlySentence = readOnlySentence
        self.readAndSendSentence = readAndSendSentence
        self.readOnlyTakesFiles = readOnlyTakesFiles
        self.readAndSendTakesFiles = readAndSendTakesFiles
        reviewedChoice = reviewing
    }

    /// The sentence of the scope `choice` has chosen.
    package func sentence(for choice: AgentApprovalChoice) -> String? {
        choice.readAndSend ? readAndSendSentence : readOnlySentence
    }

    /// Whether the sheet shows "Ask before sending files from this Mac" for the scope `choice` has chosen: only while the
    /// running agent's catalog offers a tool that takes files there (AA 4.2).
    package func offersFileQuestion(for choice: AgentApprovalChoice) -> Bool {
        choice.readAndSend ? readAndSendTakesFiles : readOnlyTakesFiles
    }

    /// The sheet's starting choice (AA 4.5): for a request, Read Only, every account on, encrypted conversations
    /// included, every ask on, files asked and nothing acknowledged, so Allow alone never grants more than reading; for
    /// a review of new abilities, the app's grants as they are, nothing acknowledged.
    package var initialChoice: AgentApprovalChoice {
        reviewedChoice
            ?? AgentApprovalChoice(readAndSend: false, accounts: Set(accounts.map(\.id)), includeEncrypted: true, notAsked: [], understood: false)
    }
}

/// One account of an approval sheet.
nonisolated package struct AgentApprovalAccount: Sendable, Hashable {
    /// The account's key.
    package let id: String
    /// Its user ID, as its checkbox names it.
    package let name: String

    /// An account of its parts.
    package init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What the person chose on an approval sheet.
nonisolated package struct AgentApprovalChoice: Sendable, Hashable {
    /// The Access pop-up: Read and Send when on, Read Only when off.
    package var readAndSend: Bool
    /// The accounts checked, by key.
    package var accounts: Set<String>
    /// "Include encrypted conversations".
    package var includeEncrypted: Bool
    /// The ask options turned off (only under Read and Send); every other kind asks first.
    package var notAsked: Set<AgentAsk>
    /// "I understand".
    package var understood: Bool
    /// "Ask before sending files from this Mac" (only while the catalog offers a tool that takes files at the scope).
    package var askFiles: Bool

    /// A choice of its parts; files are asked unless `askFiles` says otherwise.
    package init(
        readAndSend: Bool, accounts: Set<String>, includeEncrypted: Bool, notAsked: Set<AgentAsk> = [], understood: Bool, askFiles: Bool = true
    ) {
        self.readAndSend = readAndSend
        self.accounts = accounts
        self.includeEncrypted = includeEncrypted
        self.notAsked = notAsked
        self.understood = understood
        self.askFiles = askFiles
    }

    /// Whether Allow is enabled for `approval`: an account is checked and, where the kind warns, "I understand" is on.
    package func canAllow(_ approval: AgentApproval) -> Bool {
        !accounts.isEmpty && (understood || !approval.needsAcknowledgement)
    }
}

/// The Agents pane's model.
package final class AgentsPaneModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: AgentsFacts
    /// The currently selected setup target.
    private var storedSetupTarget = 0
    /// Carries out an action.
    package let perform: (AgentsAction) -> Void

    /// A model over `facts`.
    package init(facts: AgentsFacts, perform: @escaping (AgentsAction) -> Void) {
        storedFacts = facts
        self.perform = perform
    }

    /// The facts shown.
    package var facts: AgentsFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The target of the pane's Copy Setup button.
    var setupTarget: Int {
        get {
            registrar.access(self, keyPath: \.setupTarget)
            return storedSetupTarget
        }
        set {
            registrar.withMutation(of: self, keyPath: \.setupTarget) { storedSetupTarget = newValue }
        }
    }

    /// The offered action of the keyboard command in the same pane state.
    package func shortcutAction(_ command: SettingsUtilityShortcut) -> AgentsAction? {
        let facts = facts
        let app = facts.chosenApp?.row
        switch command {
        case .toggleAgentAccess where facts.access != .reading:
            return .enable(!facts.enabled)
        case .retryAgentAccess where facts.accessWriteFailed || facts.access == .unreadable || (facts.enabled && facts.apps == .unreadable):
            return .reread
        case .copyAgentSetup where facts.enabled:
            return .copySetup(setupTarget)
        case .reviewAgent where facts.enabled:
            guard case .listed(let rows) = facts.apps, let chosen = facts.selectedRequest else { return nil }
            return rows.first { $0.id == chosen }?.review
        case .agentActivity where facts.enabled:
            return app.map { .showActivity($0.id) }
        case .removeAgent where facts.enabled:
            return app.map { .ask(.remove($0.id, name: $0.name)) }
        case .forgetAgents where facts.enabled && facts.hasApps:
            return .ask(.forgetAll)
        default:
            return nil
        }
    }

    /// The composition read new facts; turning access on or off shows at once.
    package func show(_ facts: AgentsFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }
}

/// Settings › Agents (3.24.13): agent access, set up, and the apps card; with access off every section below is dimmed
/// and inert. A request a notice named is the card's chosen row.
struct AgentsPane: View {
    /// The pane's model.
    let model: AgentsPaneModel

    /// The pane.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(AgentsCopy.agentAccess) {
                PrefsCheckboxRow(AgentsCopy.letApps, help: AgentsCopy.letAppsHelp, isOn: Binding(get: { facts.enabled }, set: { model.perform(.enable($0)) }))
                    .disabled(facts.access == .reading)
                if facts.accessWriteFailed || facts.access == .unreadable {
                    PrefsStatusLine(
                        facts.accessWriteFailed ? AgentsCopy.accessFailed : AgentsCopy.accessUnreadable,
                        button: PrefsButton(AgentsCopy.tryAgain) { model.perform(.reread) }
                    )
                    .padding(.bottom, 10)
                } else if facts.access == .known(false) {
                    PrefsText(AgentsCopy.turnOn, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.bottom, 10)
                }
            }
            Group {
                if !facts.steps.isEmpty || facts.stepAnswerEnded != nil {
                    PrefsSectionDivider()
                    AgentStepsSection(steps: facts.steps, failed: facts.stepAnswerFailed, ended: facts.stepAnswerEnded, perform: model.perform)
                }
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.setUp) {
                    HStack(alignment: .center, spacing: 8) {
                        PopUpButton(items: AgentsCopy.targets, selection: Binding(get: { model.setupTarget }, set: { model.setupTarget = $0 }))
                            .controlSize(.large).frame(minWidth: 240, alignment: .leading).fixedSize()
                            .accessibilityLabel(AgentsCopy.setUp)
                        Button(AgentsCopy.copySetup) { model.perform(.copySetup(model.setupTarget)) }
                            .buttonStyle(PrefsButtonStyle()).accessibilityLabel(AgentsCopy.copySetup)
                    }
                    PrefsText(AgentsCopy.uses(facts.helperPath), role: .prefsHelp, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
                        .padding(.top, 4).padding(.bottom, 10)
                }
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.apps) {
                    apps(facts)
                }
                if let chosen = facts.chosenApp {
                    PrefsSectionDivider()
                    AgentAppSection(app: chosen.row, detail: chosen.detail, failed: facts.changeFailed, perform: model.perform)
                }
                if facts.hasApps {
                    PrefsSectionDivider()
                    PrefsSection(AgentsCopy.forget) {
                        PrefsButtonRow([PrefsButton(AgentsCopy.forgetAll) { model.perform(.ask(.forgetAll)) }])
                        if facts.changeFailed && facts.chosenApp == nil {
                            PrefsStatusLine(AgentsCopy.changeFailed).padding(.bottom, 10)
                        }
                    }
                }
            }
            .opacity(facts.enabled ? 1 : 0.5)
            .disabled(!facts.enabled)
        }
        .sheet(item: Binding(get: { model.facts.approval }, set: { shown in
            if shown == nil, let code = model.facts.approval?.code {
                model.perform(.deny(code))
            }
        })) { approval in
            AgentApprovalSheet(
                approval: approval, failed: model.facts.approvalFailed, saving: model.facts.approvalSaving,
                submitted: model.facts.submittedApproval, perform: model.perform)
        }
        .background {
            // The activity sheet and the alerts hang off a view no section dims or disables, so neither inherits a
            // switched-off pane's inertness.
            Color.clear
                .sheet(isPresented: Binding(get: { model.facts.activity != nil }, set: { shown in
                    if !shown, model.facts.activity != nil {
                        model.perform(.closeActivity)
                    }
                })) {
                    AgentActivitySheet(model: model)
                }
                .agentsConfirmation(model) { $0 != .clearHistory }
        }
    }

    /// The apps card, or the line in its place.
    @ViewBuilder private func apps(_ facts: AgentsFacts) -> some View {
        switch facts.apps {
        case .reading:
            PrefsStatusLine(AgentsCopy.appsReading).padding(.bottom, 10)
        case .unreadable:
            PrefsStatusLine(AgentsCopy.appsUnreadable, button: PrefsButton(AgentsCopy.tryAgain) { model.perform(.reread) }).padding(.bottom, 10)
        case .listed(let rows):
            PrefsListCard(rows: rows.map(\.id), empty: AgentsCopy.noApps) { id in
                if let app = rows.first(where: { $0.id == id }) {
                    row(app, chosen: app.id == facts.selectedRequest)
                }
            }
            .padding(.bottom, 10)
            if let chosen = facts.selectedRequest {
                if let review = rows.first(where: { $0.id == chosen })?.review {
                    Button(AgentsCopy.review) { model.perform(review) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                        .accessibilityLabel(AgentsCopy.review).padding(.bottom, 10)
                    if facts.agentNotStarted {
                        PrefsText(AgentsCopy.agentNotStarted, role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
                    }
                } else if !rows.contains(where: { $0.id == chosen }) {
                    PrefsText(AgentsCopy.requestGone, role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
                }
            }
        }
    }

    /// One app: its name over its status, the chosen row tinted, the row under the pointer in `rowHover` with the
    /// pointing hand (`PrefsCardRow`). The row is a button whose one action chooses it, so a
    /// click, VoiceOver's press and Full Keyboard Access's Space all choose it the same way, and the pane works without
    /// the notice that names a request (AA 4.4 step 7). VoiceOver reads it as the app's name and status, selected when
    /// it is the chosen row.
    private func row(_ app: AgentAppRow, chosen: Bool) -> some View {
        Button {
            model.perform(.choose(app.id))
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                PrefsText(app.name, role: .prefsLabel, colour: .fixed(.bodyText))
                if let origin = app.origin {
                    PrefsText(origin, role: .prefsHelp, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
                }
                PrefsText(app.status, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prefsCardRow(chosen: chosen)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AgentsCopy.rowLabel(app))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The decorative icon of an approval sheet's app, loaded only when the app or display size changes.
package typealias AgentAppIconImageView = CachedFormIconImageView<AgentAppIcon>

/// Displays the measured app's icon beside the approval heading.
@MainActor
private func agentAppIconView(icon: AgentAppIcon, side: CGFloat) -> some View {
    NativeFormControl(size: CGSize(width: side, height: side), make: { AgentAppIconImageView() }) { view in
        view.show(icon, side: side) { icon.image(side: side) }
    }
}

/// The approval sheet of a pending request, or of an approved app's new abilities (AA 4.5, 4.2; DESIGN.md 3.24.13): the
/// measured app's icon (the generic executable icon for unsigned code), its title and signer lines, the request's code,
/// the kind's warning with "I understand", the Access pop-up (Read Only first) with its sentence, one checkbox per
/// account, "Include encrypted conversations", the two confirmations only under Read and Send, "Ask before sending files
/// from this Mac" only while the catalog offers a tool that takes files at the chosen scope, the footnote, and Don't
/// Allow (the default button and Escape) before Allow, so Return never grants.
package struct AgentApprovalSheet: View {
    /// The request's approval.
    let approval: AgentApproval
    /// Whether the last answer could not be written.
    let failed: Bool
    /// Whether the current decision waits for the account's write.
    let saving: Bool
    /// The choices the request actually captured.
    let submitted: AgentApprovalChoice?
    /// Carries out Allow or Don't Allow.
    let perform: (AgentsAction) -> Void
    /// What the person chose so far.
    @State private var choice: AgentApprovalChoice?

    /// The icon's side (C68's alert icon).
    package static let iconSide = SheetReviewRowStyle.approvalIconSide

    /// The sheet of `approval`, saying so when its last answer could not be written; its buttons run `perform`.
    package init(
        approval: AgentApproval, failed: Bool, saving: Bool = false, submitted: AgentApprovalChoice? = nil,
        perform: @escaping (AgentsAction) -> Void
    ) {
        self.approval = approval
        self.failed = failed
        self.saving = saving
        self.submitted = submitted
        self.perform = perform
    }

    /// The sheet.
    package var body: some View {
        let current = (saving ? submitted : nil) ?? choice ?? submitted ?? approval.initialChoice
        let deny = { perform(.deny(approval.code)) }
        let allow = { perform(.allow(approval.code, current)) }
        let canAllow = !saving && current.canAllow(approval)
        FormSheet(approval.title, allowsClose: !saving, bodyFit: .settingsReview, close: deny, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.denyAppRequest, enabled: !saving, perform: deny),
            SheetShortcutAction(SearchCallFileShortcuts.allowAppRequest, enabled: canAllow, perform: allow),
        ]) {
            SheetReviewRows(.approval) {
                agentAppIconView(icon: approval.icon, side: Self.iconSide).frame(width: Self.iconSide, height: Self.iconSide)
                ForEach(approval.lines, id: \.self) { line in
                    PrefsText(line, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
                if approval.subject == .request {
                    PrefsText(AgentsCopy.requestLine(approval.code), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
                if let warning = approval.warning {
                    PrefsText(warning, role: .prefsBody, colour: .fixed(.bodyText)).padding(.top, 6)
                }
                if approval.needsAcknowledgement {
                    PrefsCheckboxRow(AgentsCopy.understand, isOn: binding(current, \.understood))
                }
                HStack(spacing: 8) {
                    PrefsText(AgentsCopy.access, role: .prefsLabel, colour: .fixed(.bodyText))
                    PopUpButton(items: AgentsCopy.scopes, selection: Binding(get: { current.readAndSend ? 1 : 0 }, set: { index in
                        var next = current
                        next.readAndSend = index == 1
                        choice = next
                    })).fixedSize().accessibilityLabel(AgentsCopy.access)
                }
                .padding(.top, 6)
                if let sentence = approval.sentence(for: current) {
                    PrefsText(sentence, role: .prefsHelp, colour: .fixed(.metaText))
                }
                ForEach(approval.accounts, id: \.id) { account in
                    PrefsCheckboxRow(account.name, isOn: Binding(get: { current.accounts.contains(account.id) }, set: { on in
                        var next = current
                        if on {
                            next.accounts.insert(account.id)
                        } else {
                            next.accounts.remove(account.id)
                        }
                        choice = next
                    }))
                }
                PrefsCheckboxRow(AgentsCopy.includeEncrypted, isOn: binding(current, \.includeEncrypted))
                if current.readAndSend {
                    ForEach(AgentAsk.allCases, id: \.self) { kind in
                        PrefsCheckboxRow(kind.title, isOn: Binding(get: { !current.notAsked.contains(kind) }, set: { on in
                            var next = current
                            if on {
                                next.notAsked.remove(kind)
                            } else {
                                next.notAsked.insert(kind)
                            }
                            choice = next
                        }))
                    }
                    PrefsText(AgentsCopy.asksHelp, role: .prefsHelp, colour: .fixed(.metaText))
                }
                if approval.offersFileQuestion(for: current) {
                    PrefsCheckboxRow(AgentsCopy.askFiles, isOn: binding(current, \.askFiles))
                }
                PrefsText(AgentsCopy.approvalFootnote, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 6)
                if failed {
                    PrefsStatusLine(AgentsCopy.approvalFailed)
                }
            }
            .disabled(saving)
        } footer: {
            if saving {
                FormFeedbackLine(.progress) {
                    SlackSpinner().frame(width: FormFeedbackStyle.progressSide, height: FormFeedbackStyle.progressSide)
                } words: {
                    PrefsText(AgentsCopy.approvalSaving, role: .prefsHelp, colour: .fixed(.metaText))
                } action: {
                    EmptyView()
                }
            }
            Button(AgentsCopy.dontAllow, action: deny).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(AgentsCopy.dontAllow).disabled(saving)
            Button(AgentsCopy.allow, action: allow).buttonStyle(PrefsButtonStyle()).firstClick(.others).fixedSize()
                .accessibilityLabel(AgentsCopy.allow).disabled(!canAllow)
        }
    }

    /// A checkbox's binding to one flag of the choice.
    private func binding(_ current: AgentApprovalChoice, _ flag: WritableKeyPath<AgentApprovalChoice, Bool>) -> Binding<Bool> {
        Binding(get: { current[keyPath: flag] }, set: { on in
            var next = current
            next[keyPath: flag] = on
            choice = next
        })
    }
}

extension AgentApproval: Identifiable {
    /// The request's code.
    package var id: String {
        code
    }
}

extension SettingsPaneViews {
    /// Agents.
    package static func agents(_ model: AgentsPaneModel) -> AnyView {
        AnyView(AgentsPane(model: model))
    }
}
