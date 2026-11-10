import FabricCore
import FabricJSON
import FabricTestHarness
import Testing

/// AA-G20 `ungrantedAccountsAreIndistinguishableFromUnknownOnes` (agent access 4.2, 5.6, 7.8, 17.5): the body
/// `scripts/generate-tool-case-index.sh` runs in `Generic/Generated/AccountsGeneric/`, one suite per scenario file
/// whose test takes that file's cases in both eras, on the fixture host. In the two-account world (alice, and alice2 on
/// a second server, both signed in to Fabric) a client granted alice only lists no trace of alice2, and the case's own
/// call names none; and for each account argument of the tool (`account`, or the `accounts` list), naming alice2 is
/// answered exactly as naming an account no one has on the same server, the two account IDs aside, and never with
/// data. A new scenario file adds its cases here with no edit.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenants, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum AccountsGeneric {
    /// An account Fabric holds but the client was not granted reads exactly like one that does not exist.
    static func ungrantedAccountsAreIndistinguishableFromUnknownOnes(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await MCPScenario.with(catalog: .withFixtures, accounts: .twoAccounts, test: test, file: file) { kit in
            // Arrange
            let ungranted = try #require(kit.world.alice2).user.userID.rawValue
            let second = try #require(kit.world.secondServer)
            let unknown = "@\(second.name("nobody").lowercased().filter { $0.isLetter || $0.isNumber })" + ":" + WorldAccounts.secondServerName
            let client = try await kit.client(.readAndSend, era: era, accounts: [kit.world.alice.key])
            let listing = try await client.listing()
            let tool = try ListedTool.named(toolCase.tool, in: listing)
            let bound = try await kit.bind(toolCase, for: tool)

            // Act
            let own = try await client.callTool(tool.name, arguments: bound.arguments)
            var pairs: [AccountProbe] = []
            for member in AccountProbe.members where tool.properties[member.name] != nil {
                let named = try await client.callTool(tool.name, arguments: member.arguments(bound.arguments, naming: ungranted))
                let nobody = try await client.callTool(tool.name, arguments: member.arguments(bound.arguments, naming: unknown))
                pairs.append(
                    AccountProbe(
                        member: member.name, ungranted: AccountProbe.text(of: named, hiding: [ungranted, unknown]),
                        unknown: AccountProbe.text(of: nobody, hiding: [ungranted, unknown]), ungrantedIsError: (try? named.decode(Bool.self, at: "is_error")) == true))
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(!AccountProbe.text(of: listing, hiding: []).contains(ungranted))
            #expect(!AccountProbe.text(of: own, hiding: []).contains(ungranted))
            for pair in pairs {
                #expect(pair.ungrantedIsError, "\(pair.member) naming the ungranted account answered with data")
                #expect(pair.ungranted == pair.unknown, "\(pair.member): the ungranted account's answer differs from an unknown one's")
            }
        }
    }
}

/// One account argument's two answers (AA-G20): naming the ungranted account and naming an unknown one, each as text
/// with both account IDs replaced by one placeholder.
struct AccountProbe: Sendable {
    /// An account argument a tool may take: its name and how it holds an account.
    struct Member: Sendable {
        /// The input's name.
        let name: String
        /// Whether it is a list of accounts.
        let isList: Bool

        /// `base` with this member naming `account`.
        func arguments(_ base: JSONObject, naming account: String) -> JSONObject {
            var arguments = base
            arguments[JSONKey(name)] = isList ? .array([.string(account)]) : .string(account)
            return arguments
        }
    }

    /// The account arguments of agent access 5.6 (`account`) and of `wait_for_events` (`accounts`, 15.5).
    static let members = [Member(name: "account", isList: false), Member(name: "accounts", isList: true)]

    /// The member.
    let member: String
    /// The answer naming the ungranted account.
    let ungranted: String
    /// The answer naming the unknown account.
    let unknown: String
    /// Whether naming the ungranted account was refused.
    let ungrantedIsError: Bool

    /// `view`'s JSON as text with every string of `hidden` replaced by `<account>`.
    static func text(of view: JSONView, hiding hidden: [String]) -> String {
        var text = String(decoding: (try? view.value().encoded()) ?? [], as: UTF8.self)
        for account in hidden {
            text = text.replacing(account, with: "<account>")
        }
        return text
    }
}
