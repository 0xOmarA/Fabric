internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The main-actor parts of a role the host runs around its runtime (PN 1.8.7, 1.11.3): the notification response
/// router, routed as `--response-routing` says, and in the app the receipt gate driven by the published attention
/// facts. Both are the production types; only their ends are the host's: navigation and launches become events, and
/// the gate's receipts become DC's mark-read commands in the account's inbox, as the app submits them.
@MainActor
final class HostSurface {
    /// The response router.
    private let router: NotificationResponseRouter
    /// The receipt gate, in an app host.
    private let receipts: ReceiptGateDriver?

    /// The surface of a host with `routing`, whose attention facts drive a receipt gate when it is an app, judged on the
    /// host's continuous clock (the clock of its commit contexts and attention facts, CR-W6-4).
    init(routing: ResponseRouting, accounts: ProcessAccounts, role: HostRole, idle: HostInputIdle, time: TimeSource, output: HostOutput) {
        router = NotificationResponseRouter(routing: routing, resolver: StoreDestinationResolver(readers: accounts), submitters: accounts)
        switch role {
        case .app:
            receipts = ReceiptGateDriver(idle: idle, clock: TimeSourceInstantClock(time), sink: HostReceipts(accounts: accounts, output: output))
        case .agent:
            receipts = nil
        }
    }

    /// Handles a notification response as the role's delegate would.
    func respond(_ delivered: DeliveredResponse) async -> ResponseOutcome {
        await router.handle(delivered)
    }

    /// Hands newly published facts to the receipt gate.
    func publish(_ facts: AttentionFacts) {
        receipts?.factsChanged(facts)
    }

    /// Runs the receipt gate until the calling task is cancelled; returns at once in an agent host.
    func runReceipts() async {
        await receipts?.run()
    }
}

/// The UI role's in-process navigation, as an event: `{"event": "activation", "data": {"target": url or "lastState"}}`.
struct HostNavigation: ActivationHandler {
    /// Where events go.
    let output: HostOutput

    /// Reports the navigation.
    func navigate(to target: ActivationTarget) async {
        output.event("activation", JSONObject(members: [JSONObject.Member(key: "target", value: .string(Self.text(of: target)))]))
    }

    /// The text of a target.
    static func text(of target: ActivationTarget) -> String {
        switch target {
        case .url(let url): url.text
        case .lastState: "lastState"
        }
    }
}

/// The platform launcher of `ActivationRelay`, as an event (PN 4.3 "Application launches from `ActivationRelay`"): the
/// test starts the UI-role host the event names, or does not, as its scenario needs.
struct HostLauncher: FreshInstanceLauncher {
    /// Where events go.
    let output: HostOutput

    /// Reports the launch the relay asked for.
    func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome {
        let value: JSONValue =
            switch activation {
            case .request(let sequence): .number(JSONNumber(sequence.value))
            case .lastState: "lastState"
            }
        output.event("launch", JSONObject(members: [JSONObject.Member(key: "activation", value: value)]))
        return .launched
    }
}

/// The receipt gate's sink in an app host: an opened room resets its marked-unread flag (`setMarkedUnread(room, false)`)
/// and records its opening (`sync.roomOpened`, DC 16),
/// each receipt becomes DC's mark-read command and each read-marker move DC's `setFullyRead`, written to the account's
/// inbox with the gate's evidence, and all three are reported as events.
struct HostReceipts: ReceiptSink {
    /// Each account's inbox and readers.
    let accounts: ProcessAccounts
    /// Where events go.
    let output: HostOutput

    /// Submits one evaluation's decision.
    func gateDecided(_ decision: GateDecision) async {
        if let opened = decision.openedRoom {
            await submit(SetMarkedUnreadCommand(room: opened.room, flag: .no), account: opened.account)
            await submit(RoomOpenedCommand(room: opened.room), account: opened.account)
            output.event(
                "roomOpened",
                JSONObject(members: [
                    JSONObject.Member(key: "account", value: .string(opened.account.rawValue)),
                    JSONObject.Member(key: "room", value: .string(opened.room.rawValue)),
                ]))
        }
        let resolver = StoreDestinationResolver(readers: accounts)
        for target in decision.receipts {
            let thread: MarkerThread =
                switch target.thread {
                case .main: .main
                case .thread(let root): .thread(root: root)
                }
            let receipt = await resolver.receiptKind(of: target.account)
            let mark = MarkReadCommand(room: target.event.room, event: target.event.event, thread: thread, receipt: receipt, evidence: target.evidence)
            await submit(mark, account: target.account)
            output.event("receipt", Self.describe(target.account, target.event))
        }
        for move in decision.readMarkers {
            await submit(SetFullyReadCommand(room: move.event.room, event: move.event.event), account: move.account)
            output.event("readMarker", Self.describe(move.account, move.event))
        }
    }

    /// Writes `payload` to `account`'s inbox on an independent lane.
    private func submit<Payload: CommandPayload>(_ payload: Payload, account: AccountKey) async {
        guard let command = try? Command(payload, lane: .independent, origin: .ui), case .submitter(let submitter) = await accounts.submitter(for: account)
        else {
            return
        }
        _ = try? await submitter.submit(command)
    }

    /// The event data of a receipt or a marker move.
    private static func describe(_ account: AccountKey, _ event: EventKey) -> JSONObject {
        JSONObject(members: [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "room", value: .string(event.room.rawValue)),
            JSONObject.Member(key: "event", value: .string(event.event.rawValue)),
        ])
    }
}
