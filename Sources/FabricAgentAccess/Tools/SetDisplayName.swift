internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `set_display_name` (agent access 15.13): changes the account's display name with the `edge.profileEdit` operation
/// the profile page and the guest page send (`GuestNameEdit.operation`, `AccountOperationCommand` on the account's
/// security lane), so it changes in every joined conversation; per-room names are the server's to keep. The change waits
/// for the user's Allow in the `display_name` step (`DisplayNameStep`), which shows the new name, unless the grant turned
/// off "Ask before changing your display name"; nothing reaches the server before Allow. When the
/// homeserver's profile already holds the name (or, with no server answering, every joined room's own member event shows
/// it) the call is `alreadyDone` with no change, so a repeated call changes nothing (an idempotent `replaces`). A server
/// refusal ends `failed` with the kind's `not_permitted`.
enum SetDisplayName: CommandTool {
    /// The new name.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The new display name.
        let displayName: NameText

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:displayName:), .account(\.account),
            Field("display_name", \.displayName, doc: "The new display name, 1 to 256 characters.", rule: .length(1...256)))
    }

    /// The display name that holds.
    struct Outcome: ToolOutput, Hashable {
        /// The display name.
        let displayName: NameText

        /// The shape.
        static let shape = ObjectShape(Outcome.init(displayName:), Field("display_name", \.displayName, doc: "The display name now."))
    }

    /// The wire name.
    static let name: ToolName = "set_display_name"
    /// The title.
    static let title: StaticString = "Set Display Name"
    /// What the model reads.
    static let description: ToolDescription =
        "Change the user's display name for an account. Returns an operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The user's own profile.
    static let actionClass = ActionClass.profile
    /// The name is replaced.
    static let effect = ToolEffect.command(.replaces)
    /// The new name, everywhere.
    static let othersSee: Set<VisibleEffect> = [.changesDisplayName]
    /// Changing the display name.
    static let asksAbout: Set<AskKind> = [.displayName]
    /// The profile bucket, not the room settings one the effect would give (12.1).
    static let rate = AccessRateClass.profile
    /// The account may set its display name (a guest only where W12.4 offers it).
    static let gate = ToolGate<Input>.account(.action(.setDisplayName))

    /// `alreadyDone` when the name already holds; otherwise the profile edit.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        if try await holds(input.displayName.userText, account: account) {
            return .alreadyDone(Outcome(displayName: input.displayName))
        }
        let edit = try context.drafts.prepare(AccountOperationCommand(GuestNameEdit.operation(input.displayName.userText)), in: nil)
        guard account.grant.asks.asks(.displayName) else {
            return .submit(edit)
        }
        return .afterFabricStep(try DisplayNameStep.step(), edit)
    }

    /// Whether the account's display name already is `name`: as the homeserver's profile answers, or, when it does not
    /// answer, as every joined room's own member event shows it.
    private static func holds(_ name: UserText, account: AccountReads) async throws(ToolError) -> Bool {
        switch try await account.profile(of: account.user) {
        case .found(let current): return current == name
        case .notFound: return false
        case .failed, .cancelled: break
        }
        let names = try await account.read(OwnDisplayNames.self)
        do throws(StoreFailure) {
            return try await names.everyJoinedRoomShows(name)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// The kind's registered success names the display name the operation set.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        guard case .displayName(let name) = try operation.result(as: AccountOperationCommand<ProfileEditOperation>.self) else {
            throw .internalFault(FaultReference.logged("set_display_name's operation succeeded with another profile change"))
        }
        return Outcome(displayName: NameText(userText: UserText(name), scalarCount: name.unicodeScalars.count))
    }
}
