import AppKit
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The gate of the pop-up replacements (`MenuPopUpIsland`), which are compiled into every bundle: a copy without the
/// suite mark never gets a driver socket, so nothing can ask for them, and AppKit's three pop-up methods keep the
/// implementations they had; with the mark, starting the driver replaces nothing, and of all the driver's commands only
/// `press-pick` does, when its request arrives. Part of `MenuBuiltAtPressTests`' serialized run, since both change the
/// process's NSMenu.
extension MenuBuiltAtPressTests {
    /// Every driver command but `press-pick` (and `quit-event`, which would end the test process), with arguments that
    /// match nothing in the test process: none may replace AppKit's pop-up calls.
    static let otherCommands: [[String]] = [
        ["tree", "5"], ["find", "label=No such control"], ["press", "label=No such control"], ["action", "label=No such control", "AXShowMenu"],
        ["set", "label=No such control", "text"], ["focus", "label=No such control"], ["select", "label=No such control"],
        ["menu", "No Such Menu/No Such Item"], ["popup-items", "label=No such control"], ["popup-pick", "label=No such control", "Item"],
        ["first-click", "label=No such control"], ["drop", "label=No such control", "middle", "/nonexistent"], ["drawn", "label=No such control"],
        ["marks", "label=No such control"], ["onscreen"], ["windows"], ["attention"], ["log-marker", "gate"], ["pressed-menu"],
    ]

    /// The driver's answer to `command` for this process, without the action that would follow it.
    static func ask(_ command: [String]) -> SuiteDriverCommands.Answer {
        let pid = ProcessInfo.processInfo.processIdentifier
        let argv = command[0] == "windows" ? command : [command[0], String(pid)] + command.dropFirst()
        return SuiteDriverCommands.answer(argv, pid: pid) { NSApplication.shared }.answer
    }

    /// A copy without the suite mark gets no driver (`SuiteDriverListener.start`, the app's launch path to the driver),
    /// and AppKit's three pop-up methods have the implementations they had before it tried.
    @Test(.scratchDirectory) func aCopyWithoutTheSuiteMarkLeavesAppKitsPopUpsAlone() throws {
        // Arrange
        MenuPopUpIsland.restore()
        MenuBuiltAtPress.reset()
        let before = MenuPopUpIsland.implementations()
        let bundle = try SuiteDriverListenerTests.bundle(suite: false)
        let root = try TestScratch.newFolder(named: "root")

        // Act
        let refusal = SuiteDriverListenerTests.refusal(socket: root.appending(path: "s", directoryHint: .notDirectory), root: root, bundle: bundle)
        let after = MenuPopUpIsland.implementations()

        // Assert
        #expect(refusal == .notATestCopy)
        #expect(before.allSatisfy { $0 != 0 })
        #expect(after == before)
        #expect(!MenuPopUpIsland.inPlace)
    }

    /// With the driver answering, no command but `press-pick` touches AppKit's pop-up methods; `press-pick` replaces them
    /// as its request arrives, also when its control is not found (it then arms nothing), and `restore` puts AppKit's
    /// back.
    @Test func onlyPressPickReplacesAppKitsPopUps() {
        // Arrange
        MenuPopUpIsland.restore()
        MenuBuiltAtPress.reset()
        let before = MenuPopUpIsland.implementations()

        // Act
        let afterEach = Self.otherCommands.map { command -> (String, Bool) in
            _ = Self.ask(command)
            return (command[0], MenuPopUpIsland.implementations() == before)
        }
        let pick = Self.ask(["press-pick", "label=No such control", "Item"])
        let replaced = MenuPopUpIsland.implementations()
        let inPlace = MenuPopUpIsland.inPlace
        let outcome = Self.ask(["pressed-menu"])
        MenuPopUpIsland.restore()
        let restored = MenuPopUpIsland.implementations()

        // Assert
        #expect(afterEach.filter { !$0.1 }.map(\.0) == [])
        #expect(pick.status != 0)
        #expect(inPlace)
        #expect(replaced.count == before.count && zip(replaced, before).allSatisfy { $0 != $1 })
        #expect(outcome.err == "no press-pick was asked for\n")
        #expect(restored == before)
    }

    /// In the sources, the replacements are put in place in one place, `MenuBuiltAtPress.prepare`, which only
    /// `press-pick` calls (and `arm`, which only `press-pick` calls): no launch code, listener or other command reaches
    /// them.
    @Test func onlyPressPickReachesTheReplacementsInTheSources() throws {
        // Arrange
        let sources = ScratchRoot.repository.appending(path: "Sources", directoryHint: .isDirectory)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }

        // Act
        var calls: [String: [String]] = [:]
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            for name in ["MenuPopUpIsland.install", "MenuBuiltAtPress.prepare(", "MenuBuiltAtPress.arm("] where code.contains(where: { $0.contains(name) }) {
                calls[name, default: []].append(file.lastPathComponent)
            }
        }

        // Assert
        #expect(calls["MenuPopUpIsland.install"] == ["MenuBuiltAtPress.swift"])
        #expect(calls["MenuBuiltAtPress.prepare("] == ["SuiteDriverCommands.swift"])
        #expect(calls["MenuBuiltAtPress.arm("] == ["SuiteDriverCommands.swift"])
    }
}

extension MenuBuiltAtPressTests {
    /// A menu the driver did not ask for goes on to the method the replacement found (AppKit's own in a copy; a stand-in
    /// here, which answers instead of tracking): unarmed, every menu; armed, the first menu after the press is taken and
    /// the next goes on, so one request takes one menu and cannot swallow a later one.
    @Test func aMenuNobodyAskedForGoesOnToAppKitsOwnPopUp() throws {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let reached = Picks()
        let unasked = Self.menu(["Add Email Address…"], picks)
        unasked.title = "unasked"
        let asked = Self.menu(["Add Email Address…"], picks)
        asked.title = "asked"
        let later = Self.menu(["Add Email Address…"], picks)
        later.title = "later"
        var answers: [Bool] = []

        // Act
        let ran = MenuPopUpIsland.withStandIn({ menu in
            reached.titles.append(menu.title)
            return false
        }) {
            MenuBuiltAtPress.prepare()
            guard MenuPopUpIsland.inPlace else { return }
            answers.append(unasked.popUp(positioning: nil, at: .zero, in: nil))
            MenuBuiltAtPress.arm(titles: ["Add Email Address…"], control: "the button")
            answers.append(asked.popUp(positioning: nil, at: .zero, in: nil))
            answers.append(later.popUp(positioning: nil, at: .zero, in: nil))
        }

        // Assert
        #expect(ran)
        #expect(reached.titles == ["unasked", "later"])
        #expect(answers == [false, true, false])
        #expect(picks.titles == ["Add Email Address…"])
        #expect(!MenuPopUpIsland.inPlace)
    }
}
