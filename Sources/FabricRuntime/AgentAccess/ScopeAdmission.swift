package import FabricWork

/// What a grant allows (agent access 4.2). Ordered: `.readAndSend` includes `.read`. It lives here, beside the
/// admission table, because the app's sheets and the agent's server must read one definition of each scope.
package enum AccessScope: String, Sendable, Hashable, Comparable, CaseIterable {
    /// Read accounts, conversations, messages, people and the directory, and wait for events.
    case read
    /// Also act as the user in the action classes `ScopeAdmission` admits.
    case readAndSend

    /// `.read` sorts before `.readAndSend`, so `held >= needed` says whether a grant covers a requirement.
    package static func < (lhs: AccessScope, rhs: AccessScope) -> Bool {
        lhs.rank < rhs.rank
    }

    /// The order of the scopes.
    private var rank: Int {
        switch self {
        case .read: 0
        case .readAndSend: 1
        }
    }
}

/// How one scope treats one action class (agent access 4.2): the cells of the admission table.
package enum ClassAdmission: Sendable, Hashable {
    /// No tool of the class acts under the scope.
    case refused
    /// The class acts under the scope on the grant alone.
    case admitted
    /// The class acts under the scope only after the user's Allow in Fabric's step sheet, per operation (4.7).
    case admittedWithFabricStep
}

/// One row of the admission table: a class's cell per scope and the clause the approval sheet's
/// generated sentence uses for it.
package struct AdmissionRow: Sendable {
    /// The cell under Read Only.
    package let readOnly: ClassAdmission
    /// The cell under Read and Send.
    package let readAndSend: ClassAdmission
    /// The class's clause in the sheet's sentence ("send messages and start conversations").
    package let clause: StaticString

    /// The cell under `scope`.
    package func admission(at scope: AccessScope) -> ClassAdmission {
        switch scope {
        case .read: readOnly
        case .readAndSend: readAndSend
        }
    }
}

/// The admission table of agent access 4.2, as data: which scope admits which action class, and each class's clause. The catalog, the dispatcher, `CommandGateway`, listing and the app's sheets all read this
/// one table, so what the user approves and what the server allows cannot drift apart. Adding a class does not compile
/// until its row is written (the `switch` has no `default`).
package enum ScopeAdmission {
    package static func row(_ actionClass: ActionClass) -> AdmissionRow {
        switch actionClass {
        case .read:
            AdmissionRow(readOnly: .admitted, readAndSend: .admitted, clause: "read your conversations and messages and wait for new ones")
        case .converse:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admitted, clause: "send messages and start conversations")
        case .membership:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admitted, clause: "join and leave conversations and answer invitations")
        case .profile:
            AdmissionRow(readOnly: .refused, readAndSend: .admitted, clause: "change your display name")
        case .roomSettings:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admitted, clause: "rename conversations")
        case .moderation:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admittedWithFabricStep,
                clause: "invite or remove people and change who can do what, each time you allow it")
        case .security:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admittedWithFabricStep,
                clause: "verify and sign out devices, each time you allow it")
        case .account:
            AdmissionRow(
                readOnly: .refused, readAndSend: .admittedWithFabricStep,
                clause: "change your account's password and addresses, each time you allow it")
        }
    }

    /// The cell of `actionClass` under `scope`.
    package static func admission(of actionClass: ActionClass, at scope: AccessScope) -> ClassAdmission {
        row(actionClass).admission(at: scope)
    }

    /// The lowest scope that admits `actionClass` in any way, or `nil` when none does.
    package static func lowestScope(admitting actionClass: ActionClass) -> AccessScope? {
        AccessScope.allCases.first { admission(of: actionClass, at: $0) != .refused }
    }
}
