import FabricTestHarness

/// A real client's declared capabilities, copied as a preset (agent access 0.2, 17.3): its era, `clientInfo`, its
/// elicitation, whether it listens for updates and whether it binds Claude Code's channel extension. `kit.client(_:profile:)`
/// connects with the profile's era and declarations; what a profile listens for and the channel binding are read by the
/// tests that drive them (AA-S10).
struct ClientProfile: Sendable, Hashable, CustomStringConvertible {
    /// The preset's name.
    let name: String
    /// The era it connects in.
    let era: MCPClientEra
    /// What it declares when it connects.
    let declaration: MCPClientDeclaration
    /// What it listens for once connected.
    let listens: ProfileListening
    /// Whether it binds the `notifications/claude/channel` extension.
    let channel: Bool
    /// Whether it keeps the first tool list it read and never lists again.
    let keepsFirstToolList: Bool

    /// Claude Code: modern, form and URL elicitation, listening for `list_changed` only.
    static let claudeCode = ClientProfile(
        name: "claudeCode", era: .modern, declaration: MCPClientDeclaration(name: "claude-code", version: "2.1.0", elicitation: .declined),
        listens: .listChanged, channel: false, keepsFirstToolList: false)
    /// Claude Code with its channel: legacy, the channel extension bound.
    static let claudeCodeChannel = ClientProfile(
        name: "claudeCodeChannel", era: .legacy, declaration: MCPClientDeclaration(name: "claude-code", version: "2.1.0", elicitation: .declined),
        listens: .nothing, channel: true, keepsFirstToolList: false)
    /// Claude Desktop: modern, declares elicitation and never answers, no listening, keeps its first tool list.
    static let claudeDesktop = ClientProfile(
        name: "claudeDesktop", era: .modern, declaration: MCPClientDeclaration(name: "claude-ai", version: "0.14.0", elicitation: .silent),
        listens: .nothing, channel: false, keepsFirstToolList: true)
    /// A generic client: modern, resource subscriptions.
    static let generic = ClientProfile(
        name: "generic", era: .modern, declaration: MCPClientDeclaration(name: "generic-client", version: "1.0.0", elicitation: .none),
        listens: .subscriptions, channel: false, keepsFirstToolList: false)
    /// A minimal client: legacy, nothing declared.
    static let minimal = ClientProfile(
        name: "minimal", era: .legacy, declaration: MCPClientDeclaration(name: "minimal-client", version: "0.1.0", elicitation: .none),
        listens: .nothing, channel: false, keepsFirstToolList: false)

    /// Every preset.
    static let all: [ClientProfile] = [.claudeCode, .claudeCodeChannel, .claudeDesktop, .generic, .minimal]

    /// The preset's name, for parameterised tests.
    var description: String {
        name
    }
}

/// What a client listens for once connected.
enum ProfileListening: Sendable, Hashable {
    /// Nothing.
    case nothing
    /// `notifications/tools/list_changed` only.
    case listChanged
    /// Resource subscriptions and every notification.
    case subscriptions
}
