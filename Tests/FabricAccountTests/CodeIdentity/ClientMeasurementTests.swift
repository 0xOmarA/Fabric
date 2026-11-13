import FabricAccount
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// AA-T27 and AA-T14: the measurement believes only the kernel, and the client tables give their documented answers
/// (agent access 3.5).
@Suite(.scratchDirectory)
struct ClientMeasurementTests {
    /// A table with a client at pid 100 and the helper at 200 under it.
    private struct World {
        /// The table.
        let table: FakeProcessTable
        /// The helper, the connecting process.
        let peer: ProcessID
    }

    /// A table with `client` at pid 100 (parent `clientParent`), the helper at 200 under it.
    private static func world(client: CodeRecord, clientParent: Int32 = 1) -> World {
        let table = FakeProcessTable()
        table.add(1, parent: 0, start: 1, code: Codes.platform("com.apple.launchd", path: "/sbin/launchd"))
        table.add(100, parent: clientParent, start: 10, code: client)
        return World(table: table, peer: table.add(200, parent: 100, start: 20, code: Codes.helper))
    }

    /// Nothing but the kernel's records decides: a hello whose parent differs from `pbi_ppid` is refused; a parent
    /// that exits, or a child that changes parent, during the measurement is refused; an application whose own
    /// parent is not launchd is unidentifiable; an honest hello is measured as its kernel parent, whatever the
    /// connecting process's own code is.
    @Test func measurementBelievesOnlyTheKernel() {
        // Arrange
        let bundles = FakeBundles(bundles: [
            Codes.claudeDesktop.executable.rawValue: BundleFacts(
                path: "/Applications/Claude.app", isApplication: true, isOwnMainExecutable: true, name: "Claude", electronFramework: "/fw"),
        ], fuseStates: ["/fw": .closed])
        let honestWorld = Self.world(client: Codes.claudeDesktop)
        let exitingWorld = Self.world(client: Codes.claudeDesktop)
        exitingWorld.table.whenCodeRead(100) { $0.exit(100) }
        let movingWorld = Self.world(client: Codes.claudeDesktop)
        movingWorld.table.whenCodeRead(100) { $0.reparent(200, to: 300) }
        let shellWorld = Self.world(client: Codes.claudeDesktop, clientParent: 50)
        shellWorld.table.add(50, parent: 1, start: 5, code: Codes.zsh)
        let impostorWorld = Self.world(client: Codes.claudeDesktop)
        impostorWorld.table.add(200, parent: 100, start: 20, code: Codes.other(Channel.tests.bundleIdentifier + ".mcp", team: "SELFSIGNED", path: "/Users/me/fabric-mcp"))

        // Act
        let honest = ClientMeasurer(table: honestWorld.table, bundles: bundles).measure(peer: honestWorld.peer, declaredParent: 100)
        let lying = ClientMeasurer(table: honestWorld.table, bundles: bundles).measure(peer: honestWorld.peer, declaredParent: 4242)
        let exiting = ClientMeasurer(table: exitingWorld.table, bundles: bundles).measure(peer: exitingWorld.peer, declaredParent: 100)
        let moving = ClientMeasurer(table: movingWorld.table, bundles: bundles).measure(peer: movingWorld.peer, declaredParent: 100)
        let notLaunchd = ClientMeasurer(table: shellWorld.table, bundles: bundles).measure(peer: shellWorld.peer, declaredParent: 100)
        let impostor = ClientMeasurer(table: impostorWorld.table, bundles: bundles).measure(peer: impostorWorld.peer, declaredParent: 100)
        let reusedPid = ClientMeasurer(table: honestWorld.table, bundles: bundles).measure(
            peer: ProcessID(pid: 200, started: ProcessStart(seconds: 99, microseconds: 0)), declaredParent: 100)

        // Assert
        guard case .measured(let client) = honest else {
            Issue.record("the honest client was not measured: \(honest)")
            return
        }
        #expect(client.code == .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claudefordesktop")))
        #expect(client.kind == .application)
        #expect(client.process.pid == 100)
        #expect(lying == .unidentifiable(.parentMismatch))
        #expect(exiting == .unidentifiable(.raced) || exiting == .unidentifiable(.unreadable))
        #expect(moving == .unidentifiable(.raced))
        #expect(notLaunchd == .unidentifiable(.applicationNotLaunchedByLaunchd))
        #expect(impostor == honest)
        #expect(reusedPid == .unidentifiable(.raced))
    }

    /// The wrapper walk steps over shells and `login` (so a terminal program measures as the terminal) and a helper in
    /// its own parent's bundle, never `sudo`; it stops at three steps, refuses start times that do not increase, and
    /// an orphan or a launchd job is no client.
    @Test func wrapperWalkStepsOverShellsAndLoginOnly() {
        // Arrange
        let bundles = FakeBundles(bundles: [
            Codes.claudeDesktop.executable.rawValue: BundleFacts(
                path: "/Applications/Claude.app", isApplication: true, isOwnMainExecutable: true, name: "Claude", electronFramework: "/fw"),
            Codes.terminal.executable.rawValue: BundleFacts(
                path: "/System/Applications/Utilities/Terminal.app", isApplication: true, isOwnMainExecutable: true, name: "Terminal", electronFramework: nil),
        ], fuseStates: ["/fw": .closed])
        let terminal = FakeProcessTable()
        terminal.add(10, parent: 1, start: 1, code: Codes.terminal)
        terminal.add(11, parent: 10, start: 2, code: Codes.login)
        terminal.add(12, parent: 11, start: 3, code: Codes.zsh)
        let terminalPeer = terminal.add(13, parent: 12, start: 4, code: Codes.helper)
        let sudo = FakeProcessTable()
        sudo.add(10, parent: 1, start: 1, code: Codes.terminal)
        sudo.add(12, parent: 10, start: 3, code: Codes.sudo)
        let sudoPeer = sudo.add(13, parent: 12, start: 4, code: Codes.helper)
        let deep = FakeProcessTable()
        deep.add(10, parent: 1, start: 1, code: Codes.terminal)
        for pid in Int32(11)...14 {
            deep.add(pid, parent: pid - 1, start: UInt64(pid), code: Codes.zsh)
        }
        let deepPeer = deep.add(15, parent: 14, start: 20, code: Codes.helper)
        let backwards = FakeProcessTable()
        backwards.add(10, parent: 1, start: 9, code: Codes.terminal)
        let backwardsPeer = backwards.add(13, parent: 10, start: 4, code: Codes.helper)
        let desktop = FakeProcessTable()
        desktop.add(10, parent: 1, start: 1, code: Codes.claudeDesktop)
        desktop.add(11, parent: 10, start: 2, code: Codes.disclaimer)
        let desktopPeer = desktop.add(12, parent: 11, start: 3, code: Codes.helper)
        let orphan = FakeProcessTable()
        let orphanPeer = orphan.add(13, parent: 1, start: 4, code: Codes.helper)

        // Act
        let viaLogin = ClientMeasurer(table: terminal, bundles: bundles).measure(peer: terminalPeer, declaredParent: 12)
        let viaSudo = ClientMeasurer(table: sudo, bundles: bundles).measure(peer: sudoPeer, declaredParent: 12)
        let tooDeep = ClientMeasurer(table: deep, bundles: bundles).measure(peer: deepPeer, declaredParent: 14)
        let decreasing = ClientMeasurer(table: backwards, bundles: bundles).measure(peer: backwardsPeer, declaredParent: 10)
        let viaDisclaimer = ClientMeasurer(table: desktop, bundles: bundles).measure(peer: desktopPeer, declaredParent: 11)
        let orphaned = ClientMeasurer(table: orphan, bundles: bundles).measure(peer: orphanPeer, declaredParent: 1)

        // Assert
        guard case .measured(let terminalClient) = viaLogin, case .measured(let sudoClient) = viaSudo,
            case .measured(let desktopClient) = viaDisclaimer
        else {
            Issue.record("expected measured clients: \(viaLogin) \(viaSudo) \(viaDisclaimer)")
            return
        }
        #expect(terminalClient.kind == .terminal && terminalClient.displayName == .listed("Terminal") && terminalClient.steps == 2)
        #expect(sudoClient.code == .platform(identifier: SigningIdentifier("com.apple.sudo")))
        #expect(sudoClient.kind == .interpreter && sudoClient.warnings.contains(.unknownPlatformBinary))
        #expect(tooDeep == .unidentifiable(.chainTooLong))
        #expect(decreasing == .unidentifiable(.startOrder))
        #expect(desktopClient.kind == .application && desktopClient.steps == 1)
        #expect(orphaned == .unidentifiable(.orphan))
    }

    /// The client tables: Developer ID and Mac App Store signatures are `.signed`, Apple Development, a Personal Team
    /// and ad-hoc are `.unstable`; platform binaries map to `.platform` with the interpreter kind; Claude Code is a
    /// command-line agent and `node` an interpreter; tmux and screen are terminals and `sshd-session` a remote
    /// session; `.application` only for an `APPL` bundle's own main executable, `.program` otherwise; the display name
    /// is the sealed bundle name, the table's name, or the signing identifier, never the file name; an Electron
    /// application with RunAsNode or NODE_OPTIONS on, or unreadable fuses, is a `.program` with the warning; timeouts
    /// and interaction quirks give their documented answers and no identity gets the custom-scheme URL route.
    @Test func clientTablesHold() {
        // Arrange
        let electron = { (state: FuseState) in
            FakeBundles(bundles: [
                Codes.claudeDesktop.executable.rawValue: BundleFacts(
                    path: "/Applications/Claude.app", isApplication: true, isOwnMainExecutable: true, name: "Claude",
                    electronFramework: "/fw"),
            ], fuseStates: ["/fw": state])
        }
        let otherApp = Codes.vouched("com.example.notes", team: "TEAMNOTES1", path: "/Applications/Notes Plus.app/Contents/MacOS/notes")
        let toolInApp = Codes.vouched("com.example.tool", team: "TEAMNOTES1", path: "/Applications/Notes Plus.app/Contents/Helpers/tool")
        let appBundles = FakeBundles(bundles: [
            otherApp.executable.rawValue: BundleFacts(
                path: "/Applications/Notes Plus.app", isApplication: true, isOwnMainExecutable: true, name: "Notes Plus", electronFramework: nil),
        ])
        let measureUnderLaunchd = { (code: CodeRecord, bundles: FakeBundles) -> ClientMeasurement in
            let table = FakeProcessTable()
            table.add(100, parent: 1, start: 10, code: code)
            let peer = table.add(200, parent: 100, start: 20, code: Codes.helper)
            return ClientMeasurer(table: table, bundles: bundles).measure(peer: peer, declaredParent: 100)
        }

        // Act
        let codes = [
            Codes.vouched("com.example.devid", team: "DEVIDTEAM1", path: "/a"), Codes.other("com.example.dev", team: "APPLEDEV01", path: "/b"),
            Codes.other("com.example.personal", team: "PERSONAL01", path: "/c"), Codes.other(nil, team: nil, path: "/d"),
            Codes.platform("com.apple.python3", path: "/usr/bin/python3"),
        ].map(\.clientCode)
        let kinds = ["com.anthropic.claude-code", "org.nodejs.node", "tmux", "com.apple.screen", "com.apple.sshd-session", "com.apple.dt.Xcode"]
            .map { ClientHostKinds.classify(.signed(team: TeamIdentifier("T"), identifier: SigningIdentifier($0)), bundle: nil).kind }
        let fuseResults = [FuseState.closed, .runnableAsNode, .unreadable].map { measureUnderLaunchd(Codes.claudeDesktop, electron($0)) }
        let ownApp = measureUnderLaunchd(otherApp, appBundles)
        let helperTool = measureUnderLaunchd(toolInApp, appBundles)

        // Assert
        #expect(codes[0] == .signed(team: TeamIdentifier("DEVIDTEAM1"), identifier: SigningIdentifier("com.example.devid")))
        #expect(codes[1...3].allSatisfy { if case .unstable = $0 { true } else { false } })
        #expect(codes[4] == .platform(identifier: SigningIdentifier("com.apple.python3")))
        #expect(ClientHostKinds.classify(codes[4], bundle: nil).kind == .interpreter)
        #expect(kinds == [.commandLineAgent, .interpreter, .terminal, .terminal, .remoteSession, .extensionHost])
        let fuseKinds = fuseResults.map { result -> ClientHostKind? in if case .measured(let client) = result { client.kind } else { nil } }
        #expect(fuseKinds == [.application, .program, .program])
        if case .measured(let client) = fuseResults[1] {
            #expect(client.warnings.contains(.electronRunnableAsNode))
        }
        guard case .measured(let app) = ownApp, case .measured(let tool) = helperTool else {
            Issue.record("expected measured clients")
            return
        }
        #expect(app.kind == .application && app.displayName == .bundleName("Notes Plus"))
        #expect(tool.kind == .program && tool.displayName == .signingIdentifier("com.example.tool"))
        #expect(ClientTimeouts.longestWait(for: .signed(team: TeamIdentifier("T"), identifier: SigningIdentifier("com.anthropic.claude-code"))) == 110)
        #expect(ClientTimeouts.longestWait(for: codes[0]) == 55)
        #expect(!InteractionQuirks.rendersElicitation(.signed(team: TeamIdentifier("T"), identifier: SigningIdentifier("com.anthropic.claudefordesktop"))))
        #expect(InteractionQuirks.rendersElicitation(codes[0]))
        #expect(ClientHostKinds.known.keys.allSatisfy { !InteractionQuirks.opensCustomSchemeURL(.signed(team: TeamIdentifier("T"), identifier: SigningIdentifier($0))) })
    }

    /// The fuse wire after Electron's sentinel is read from fixture framework binaries with each state: both fuses off
    /// is closed, either on is runnable, a removed fuse counts as off, and a truncated or missing wire is unreadable.
    /// The reader takes the binary a mebibyte at a time, so one closed binary places the sentinel across the first
    /// chunk's end (its first 10 bytes in the first chunk) and is read through the carried tail; the other binaries
    /// are small, since a long run of padding before the sentinel shows nothing more.
    @Test func electronFusesAreReadFromTheFrameworkBinary() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "fuses")
        let sentinel = Array("dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX".utf8)
        let padding = [UInt8](repeating: 0x5A, count: 64)
        let closed = [UInt8(1), 8] + Array("01000000".utf8)
        let wires: [String: [UInt8]] = [
            "closed": padding + sentinel + closed, "runAsNode": padding + sentinel + [1, 8] + Array("11000000".utf8),
            "nodeOptions": padding + sentinel + [1, 8] + Array("00100000".utf8),
            "removed": padding + sentinel + [1, 8] + Array("r0r00000".utf8),
            "truncated": padding + sentinel + [1, 8] + Array("01".utf8),
            "wrongVersion": padding + sentinel + [2, 8] + Array("00000000".utf8),
            "acrossChunks": [UInt8](repeating: 0x5A, count: (1 << 20) - 10) + sentinel + closed,
        ]
        var files: [String: URL] = [:]
        for (name, bytes) in wires {
            let url = scratch.appending(path: name)
            try Data(bytes).write(to: url)
            files[name] = url
        }
        let missing = scratch.appending(path: "missing")
        try Data(padding).write(to: missing)

        // Act
        let states = files.mapValues { ElectronFuses.read(frameworkBinary: $0) }
        let none = ElectronFuses.read(frameworkBinary: missing)

        // Assert
        #expect(states["closed"] == .closed)
        #expect(states["runAsNode"] == .runnableAsNode)
        #expect(states["nodeOptions"] == .runnableAsNode)
        #expect(states["removed"] == .closed)
        #expect(states["truncated"] == .unreadable)
        #expect(states["wrongVersion"] == .unreadable)
        #expect(states["acrossChunks"] == .closed)
        #expect(none == .unreadable)
    }

    /// Weaker oracle (the system itself, no third party can vouch for a signature here): the real table measures a
    /// child of this test process: `/bin/sleep` is Apple platform code, and the test process, which is not signed by
    /// Developer ID, measures as unstable code at its own path.
    @Test func systemTableMeasuresRealProcesses() throws {
        // Arrange
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let table = SystemProcessTable()

        // Act
        let childRecord = try table.process(child.processIdentifier)
        let childCode = try table.code(child.processIdentifier)
        let ownCode = try table.code(getpid())

        // Assert
        #expect(childRecord.parent == getpid())
        #expect(childCode.clientCode == .platform(identifier: SigningIdentifier("com.apple.sleep")))
        guard case .unstable(_, let path) = ownCode.clientCode else {
            Issue.record("the test process measured as \(ownCode.clientCode)")
            return
        }
        #expect(path.rawValue.hasSuffix("swiftpm-testing-helper") || path.rawValue.contains("xctest") || path.rawValue.contains("Tests"))
    }
}
