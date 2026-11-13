/// What kind of program a measured client is (agent access 3.5). Only `.application` is accepted as itself; every
/// other kind gets a warning and an "I understand" in the approval sheet, because any program that can run it gets
/// the access.
package enum ClientHostKind: String, Sendable, Hashable, CaseIterable {
    /// A graphical application that is itself the MCP client (Claude Desktop), accepted as such only when launchd is
    /// its parent and, for an Electron app, its RunAsNode and NODE_OPTIONS fuses are off.
    case application
    /// A command-line agent any program can start with a prompt (Claude Code, Codex CLI, Gemini CLI).
    case commandLineAgent
    /// A terminal emulator (Terminal, iTerm2, Ghostty, WezTerm, kitty, Alacritty, Warp, tmux, screen).
    case terminal
    /// A script interpreter (python, node, ruby, perl, bun, deno, osascript).
    case interpreter
    /// An editor that hosts extensions (Visual Studio Code and its forks, Xcode).
    case extensionHost
    /// A remote session into this Mac (`sshd-session`, `sshd`).
    case remoteSession
    /// Any other program, and every helper or tool that is not the main executable of an application bundle.
    case program
}

/// One known identity: the kind and the name Fabric shows for it.
package struct KnownClient: Sendable, Hashable {
    /// The kind.
    package let kind: ClientHostKind
    /// The name in sheets and notices.
    package let name: String
}

/// The table of known identities (agent access 3.5), the only place a signing identifier selects a host kind. It
/// never grants anything; an identity with no entry gets a default that never removes a warning.
package enum ClientHostKinds {
    /// Known identities by signing identifier (platform binaries and Developer ID code alike).
    package static let known: [String: KnownClient] = [
        "com.anthropic.claudefordesktop": KnownClient(kind: .application, name: "Claude"),
        "com.anthropic.claude-code": KnownClient(kind: .commandLineAgent, name: "Claude Code"),
        "claude": KnownClient(kind: .commandLineAgent, name: "Claude Code"),
        "codex": KnownClient(kind: .commandLineAgent, name: "Codex CLI"),
        "gemini": KnownClient(kind: .commandLineAgent, name: "Gemini CLI"),
        "com.apple.Terminal": KnownClient(kind: .terminal, name: "Terminal"),
        "com.googlecode.iterm2": KnownClient(kind: .terminal, name: "iTerm2"),
        "com.mitchellh.ghostty": KnownClient(kind: .terminal, name: "Ghostty"),
        "com.github.wez.wezterm": KnownClient(kind: .terminal, name: "WezTerm"),
        "net.kovidgoyal.kitty": KnownClient(kind: .terminal, name: "kitty"),
        "org.alacritty": KnownClient(kind: .terminal, name: "Alacritty"),
        "dev.warp.Warp-Stable": KnownClient(kind: .terminal, name: "Warp"),
        "tmux": KnownClient(kind: .terminal, name: "tmux"),
        "com.apple.screen": KnownClient(kind: .terminal, name: "screen"),
        "com.apple.python3": KnownClient(kind: .interpreter, name: "python3"),
        "com.apple.ruby": KnownClient(kind: .interpreter, name: "ruby"),
        "com.apple.perl": KnownClient(kind: .interpreter, name: "perl"),
        "com.apple.perl5": KnownClient(kind: .interpreter, name: "perl"),
        "com.apple.osascript": KnownClient(kind: .interpreter, name: "osascript"),
        "node": KnownClient(kind: .interpreter, name: "node"),
        "org.nodejs.node": KnownClient(kind: .interpreter, name: "node"),
        "bun": KnownClient(kind: .interpreter, name: "bun"),
        "deno": KnownClient(kind: .interpreter, name: "deno"),
        "org.python.python": KnownClient(kind: .interpreter, name: "python"),
        "com.microsoft.VSCode": KnownClient(kind: .extensionHost, name: "Visual Studio Code"),
        "com.todesktop.230313mzl4w4u92": KnownClient(kind: .extensionHost, name: "Cursor"),
        "com.exafunction.windsurf": KnownClient(kind: .extensionHost, name: "Windsurf"),
        "com.apple.dt.Xcode": KnownClient(kind: .extensionHost, name: "Xcode"),
        "com.apple.sshd-session": KnownClient(kind: .remoteSession, name: "a remote session (SSH)"),
        "com.apple.sshd": KnownClient(kind: .remoteSession, name: "a remote session (SSH)"),
    ]

    /// The signing identifiers of Claude Code, the only client that reads Claude Code channel pushes (agent access 8.7,
    /// 16): Settings offers the push options only for an app measured as signed code with one of them (owner decision
    /// 15: no control the client cannot honour). It grants nothing; the server decides each push from the grant.
    package static let claudeCode: Set<String> = ["com.anthropic.claude-code", "claude"]

    /// Whether `code` is Claude Code as the measurement names it: signed code with one of `claudeCode`'s identifiers.
    package static func isClaudeCode(_ code: ClientCode) -> Bool {
        guard case .signed(_, let identifier) = code else {
            return false
        }
        return claudeCode.contains(identifier.rawValue)
    }

    /// Platform binaries the walk steps over to their parent: shells, `env` and `login` (Terminal and iTerm2 start
    /// every shell under `login`). `sudo` is never stepped over.
    package static let wrappers: Set<String> = [
        "com.apple.sh", "com.apple.zsh", "com.apple.bash", "com.apple.dash", "com.apple.ksh", "com.apple.env",
        "com.apple.login",
    ]

    /// The kind and listed name of measured code: the table's entry, else the default (agent access 3.5): an
    /// `.application` only for the main executable of an `APPL` bundle measured as signed or platform code, the
    /// interpreter warning for an unknown platform binary, `.program` for everything else.
    package static func classify(_ code: ClientCode, bundle: BundleFacts?) -> HostClassification {
        switch code {
        case .signed(_, let identifier), .platform(let identifier):
            if let known = known[identifier.rawValue] {
                return HostClassification(kind: known.kind, listedName: known.name)
            }
            if let bundle, bundle.isApplication, bundle.isOwnMainExecutable {
                return HostClassification(kind: .application, listedName: nil)
            }
            if case .platform = code {
                return HostClassification(kind: .interpreter, listedName: nil)
            }
            return HostClassification(kind: .program, listedName: nil)
        case .unstable:
            return HostClassification(kind: .program, listedName: nil)
        }
    }
}

/// The kind of measured code and its listed name, when the table has one.
package struct HostClassification: Sendable, Hashable {
    /// The kind.
    package let kind: ClientHostKind
    /// The table's name, when listed.
    package let listedName: String?
}

/// What the measured code's bundle says, read from its sealed `Info.plist`.
package struct BundleFacts: Sendable, Hashable {
    /// The bundle's path.
    package let path: String
    /// Whether `CFBundlePackageType` is `APPL`.
    package let isApplication: Bool
    /// Whether the measured executable is the bundle's own `CFBundleExecutable`.
    package let isOwnMainExecutable: Bool
    /// `CFBundleDisplayName`, else `CFBundleName`.
    package let name: String?
    /// Whether the bundle holds the Electron framework.
    package let electronFramework: String?

    /// Facts of one bundle.
    package init(path: String, isApplication: Bool, isOwnMainExecutable: Bool, name: String?, electronFramework: String?) {
        self.path = path
        self.isApplication = isApplication
        self.isOwnMainExecutable = isOwnMainExecutable
        self.name = name
        self.electronFramework = electronFramework
    }
}
