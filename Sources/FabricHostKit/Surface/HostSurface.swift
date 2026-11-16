internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import Synchronization

/// The main-actor parts of a role the host runs around its runtime (PN 1.8.7, 1.11.3): the notification response
/// router, routed as `--response-routing` says, and in the app the receipt gate driven by the published attention
/// facts. Both are the production types; only their ends are the host's: navigation and launches become events, and
/// the gate's receipts become DC's mark-read commands in the account's inbox, as the app submits them.
///
/// Each publication of facts is numbered, and every evaluation of the gate is reported with the number of the facts it
/// judged (the event `gate`), so a test that shows the gate a state in which it must send nothing waits for that
/// evaluation instead of a fixed time before it looks.
@MainActor
final class HostSurface {
    /// The response router.
    private let router: NotificationResponseRouter
    /// The receipt gate, in an app host.
    private let receipts: ReceiptGateDriver?
    /// The publications of facts so far, shared with the gate's sink.
    private let publications: GatePublications
    /// The conversations' Send Read Receipts switches the receipts read (the `receiptSwitch` line).
    nonisolated let receiptSwitches: HostReceiptSwitches

    /// The surface of a host with `routing`, whose attention facts drive a receipt gate when it is an app, judged on the
    /// host's continuous clock (the clock of its commit contexts and attention facts, CR-W6-4).
    init(routing: ResponseRouting, accounts: ProcessAccess, role: HostRole, idle: HostInputIdle, time: TimeSource, output: HostOutput) {
        let switches = HostReceiptSwitches()
        receiptSwitches = switches
        router = NotificationResponseRouter(routing: routing, resolver: StoreDestinationResolver(readers: accounts), submitters: accounts)
        let publications = GatePublications()
        self.publications = publications
        switch role {
        case .app:
            receipts = ReceiptGateDriver(
                idle: idle, clock: TimeSourceInstantClock(time), sink: HostReceipts(accounts: accounts, output: output, publications: publications, switches: switches))
        case .agent:
            receipts = nil
        }
    }

    /// Handles a notification response as the role's delegate would.
    func respond(_ delivered: DeliveredResponse) async -> ResponseOutcome {
        await router.handle(delivered)
    }

    /// Hands newly published facts to the receipt gate; returns the publication's number, which the gate's evaluation
    /// of these facts reports.
    func publish(_ facts: AttentionFacts) -> Int {
        let number = publications.advance()
        receipts?.factsChanged(facts)
        return number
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
/// inbox with the gate's evidence, and all three are reported as events. Every evaluation, an empty one too, ends with
/// the event `gate`: the number of the publication whose facts it judged and how many receipts and marker moves it
/// decided.
///
/// ```
/// ← {"event": "gate", "data": {"publication": 4, "receipts": 0, "readMarkers": 0, "at": 812}}
/// ```
struct HostReceipts: ReceiptSink {
    /// Each account's inbox and readers.
    let accounts: ProcessAccess
    /// Where events go.
    let output: HostOutput
    /// The publications of facts so far.
    let publications: GatePublications
    /// The conversations' Send Read Receipts switches.
    let switches: HostReceiptSwitches

    /// Submits one evaluation's decision through the app's own submission (`GateSubmission`), the conversations' Send
    /// Read Receipts switches read from `switches` (the `receiptSwitch` line), and reports each command as an event. The
    /// publication number is read first: the driver calls this nonisolated (nonsending) method on its main actor right
    /// after it read the facts, with no suspension in between, and facts are published on that actor too, so no
    /// publication can come between the facts the evaluation judged and this reading.
    func gateDecided(_ decision: GateDecision) async {
        let publication = publications.current
        let switches = switches
        let output = output
        await GateSubmission(accounts: accounts) { room, account in switches.value(of: room, account: account) }.submit(decision) { write in
            switch write {
            case .roomOpened(let account, let room):
                output.event(
                    "roomOpened",
                    JSONObject(members: [
                        JSONObject.Member(key: "account", value: .string(account.rawValue)),
                        JSONObject.Member(key: "room", value: .string(room.rawValue)),
                    ]))
            case .receipt(let account, let event, let kind):
                output.event("receipt", Self.describe(account, event, kind: kind))
            case .readMarker(let account, let event):
                output.event("readMarker", Self.describe(account, event))
            }
        }
        output.event(
            "gate",
            JSONObject(members: [
                JSONObject.Member(key: "publication", value: .number(JSONNumber(Int64(publication)))),
                JSONObject.Member(key: "receipts", value: .number(JSONNumber(Int64(decision.receipts.count)))),
                JSONObject.Member(key: "readMarkers", value: .number(JSONNumber(Int64(decision.readMarkers.count)))),
            ]))
    }

    /// The event data of a receipt (with its type, `read` or `readPrivate`) or a marker move.
    private static func describe(_ account: AccountKey, _ event: EventKey, kind: OwnReceiptKind? = nil) -> JSONObject {
        var members = [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "room", value: .string(event.room.rawValue)),
            JSONObject.Member(key: "event", value: .string(event.event.rawValue)),
        ]
        if let kind {
            let name =
                switch kind {
                case .read: "read"
                case .readPrivate: "readPrivate"
                }
            members.append(JSONObject.Member(key: "kind", value: .string(name)))
        }
        return JSONObject(members: members)
    }
}

/// Each conversation's Send Read Receipts switch in a host, as the `receiptSwitch` line sets it: the host has no window,
/// so a test turns the switch that the app's details would (DESIGN.md 3.13.2), and the gate's receipts read it through
/// the app's own rule (`GateSubmission`, `ReceiptKindRule`).
final class HostReceiptSwitches: Sendable {
    /// The turned switches, by account and room.
    private let values = Mutex<[String: Bool]>([:])

    /// No switch turned.
    init() {}

    /// Turns `room`'s switch of `account` on or off, or back to never turned (`nil`).
    func set(_ value: Bool?, of room: RoomId, account: AccountKey) {
        values.withLock { $0[Self.key(room, account)] = value }
    }

    /// The switch as the rule reads it.
    func value(of room: RoomId, account: AccountKey) -> ConversationReceiptSwitch {
        switch values.withLock({ $0[Self.key(room, account)] }) {
        case true?: .on
        case false?: .off
        case nil: .untouched
        }
    }

    /// The table key.
    private static func key(_ room: RoomId, _ account: AccountKey) -> String {
        account.rawValue + "|" + room.rawValue
    }
}

/// The count of attention-fact publications in a host: `HostSurface` advances it before it hands facts to the gate, and
/// the gate's sink reads it to name the facts an evaluation judged.
final class GatePublications: Sendable {
    /// The publications so far; 0 before the first.
    private let count = Mutex(0)

    /// No publication yet.
    init() {}

    /// Counts one more publication; returns its number.
    func advance() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }

    /// The number of the latest publication.
    var current: Int {
        count.withLock { $0 }
    }
}
