import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricStrings
@testable import FabricUI
import SwiftUI
import Testing

/// Account Information as a person reads it (DESIGN 3.24.2): the photo's failure line across the section, Online status
/// that says it could not be read, a Find Me box whose state is not known drawn mixed, and each address read with its
/// kind (C-284, C-285, C-287, C-288).
@MainActor
struct AccountInformationReadingTests {
    /// An email address of the account.
    static let email = "ava@example.org"
    /// A phone number of the account.
    static let phone = "447700900123"

    /// The form's facts, with `change` applied.
    static func facts(_ change: (inout AccountFormFacts) -> Void = { _ in }) throws -> AccountFormFacts {
        var facts = try ProfilePhotoTests.facts(hasPhoto: true)
        change(&facts)
        return facts
    }

    /// A photo change that failed draws its line across the section's measure, starting where the fields start, not in
    /// the 64 pt column beside them, where its words would wrap one by one (C-288).
    @Test func aPhotoFailureLineRunsAcrossTheSection() async throws {
        // Arrange
        let failure = AccountFormFailure(row: .photo, sentence: AccountFormCopy.photoFailed, retry: nil, attempt: 1)
        let model = AccountFormModel(facts: try Self.facts { $0.failures = [.photo: failure] }) { _ in }

        // Act
        let form = await HostedForm(model)
        let line = await form.frame(of: AccountFormCopy.photoFailed)
        let photo = try #require(ProfilePhotoTests.descendants(of: form.host).compactMap { $0 as? ProfilePhotoButton }.first)
        let photoFrame = form.window.convertToScreen(photo.convert(photo.bounds, to: nil))
        form.close()

        // Assert
        let drawn = try #require(line, "the photo's failure line is not drawn")
        #expect(drawn.minX < photoFrame.minX - 100, "line \(drawn), photo \(photoFrame)")
        #expect(drawn.width > photoFrame.width * 2, "line \(drawn), photo \(photoFrame)")
    }

    /// Online status that could not be read stays, says so and offers Try Again, which reads it again, rather than
    /// leaving the section out (C-287).
    @Test func unreadableOnlineStatusSaysSoWithTryAgain() async throws {
        // Arrange
        var performed: [AccountFormAction] = []
        let model = AccountFormModel(facts: try Self.facts { $0.showOnline = nil; $0.presenceUnreadable = true }) { performed.append($0) }
        let form = await HostedForm(model)
        let labels = await form.labels(showing: AccountFormCopy.presenceUnreadable)

        // Act
        let pressed = form.press(AccountFormCopy.tryAgain)
        form.close()

        // Assert
        #expect(labels.contains(AccountFormCopy.onlineStatus), "\(labels)")
        #expect(labels.contains(AccountFormCopy.presenceUnreadable), "\(labels)")
        #expect(pressed)
        #expect(performed == [.readPresence])
    }

    /// An own status that could not be read, with Show When I'm Online read, keeps the checkbox and puts the line
    /// saying so with Try Again in the Status field's place, which reads it again (C-287: the setting held it, but no
    /// test read the form's line, so Account information could drop it and nothing failed).
    @Test func unreadableOwnStatusSaysSoWithTryAgain() async throws {
        // Arrange
        var performed: [AccountFormAction] = []
        let model = AccountFormModel(facts: try Self.facts { $0.showOnline = true; $0.statusUnreadable = true }) { performed.append($0) }
        let form = await HostedForm(model)
        let labels = await form.labels(showing: AccountFormCopy.statusUnreadable)

        // Act
        let pressed = form.press(AccountFormCopy.tryAgain)
        form.close()

        // Assert
        #expect(labels.contains(AccountFormCopy.onlineStatus), "\(labels)")
        #expect(labels.contains(AccountFormCopy.showOnline), "\(labels)")
        #expect(labels.contains(AccountFormCopy.statusUnreadable), "\(labels)")
        #expect(pressed)
        #expect(performed == [.readPresence])
    }

    /// A Find Me box Fabric has not asked the identity server about shows the mixed state, never an unchecked box, and
    /// the checked and unchecked ones show theirs (C-285).
    @Test func aFindMeBoxNotAskedYetIsMixed() async throws {
        // Arrange
        let other = "noor@example.org"
        let model = AccountFormModel(facts: try Self.facts { facts in
            facts.contacts = .listed([Self.email, other, Self.phone], kinds: [Self.email: .email, other: .email, Self.phone: .phone])
            facts.findMe = FindMeFacts(server: "vector.im", boxes: [Self.email: .unknown, other: .checked, Self.phone: .unchecked])
        }) { _ in }

        // Act
        let form = await HostedForm(model)
        let marks = ProfilePhotoTests.descendants(of: form.host).compactMap { $0 as? FabricChoiceMark }
        let states = Dictionary(marks.map { ($0.cell?.accessibilityLabel() ?? "", $0.state) }, uniquingKeysWith: { first, _ in first })
        form.close()

        // Assert
        let mixed = states.filter { $0.value == .mixed }.map(\.key)
        #expect(mixed.count == 1, "\(states)")
        #expect(mixed.first?.contains(Self.email) == true, "\(states)")
        #expect(states.contains { $0.key.contains(other) && $0.value == .on }, "\(states)")
        #expect(states.contains { $0.key.contains(AccountFormCopy.shown(Self.phone, kind: .phone)) && $0.value == .off }, "\(states)")
    }

    /// An assistive client reads each Find Me box as a checkbox with its state, wherever it meets it: 1 checked, 0
    /// unchecked, and "not checked yet" for one not asked; an empty value given to a known box hid both states from
    /// VoiceOver and from B21 out of process (in process the empty value reads as none, so B21 is the failing check).
    @Test func aFindMeBoxReadsItsStateToAnAssistiveClient() async throws {
        // Arrange
        let other = "noor@example.org"
        let model = AccountFormModel(facts: try Self.facts { facts in
            facts.contacts = .listed([Self.email, other, Self.phone], kinds: [Self.email: .email, other: .email, Self.phone: .phone])
            facts.findMe = FindMeFacts(server: "vector.im", boxes: [Self.email: .unknown, other: .checked, Self.phone: .unchecked])
        }) { _ in }

        // Act
        let form = await HostedForm(model)
        let boxes = await form.checkboxes(count: 3)
        form.close()

        // Assert
        let values = { (address: String) in boxes.filter { $0.label.contains(address) }.map(\.value) }
        #expect(!values(other).isEmpty && values(other).allSatisfy { $0 == "1" }, "\(boxes)")
        let phone = AccountFormCopy.shown(Self.phone, kind: .phone)
        #expect(!values(phone).isEmpty && values(phone).allSatisfy { $0 == "0" }, "\(boxes)")
        #expect(!values(Self.email).isEmpty && values(Self.email).allSatisfy { $0 == L10n.findMeNotChecked() }, "\(boxes)")
    }

    /// Each address is read with its kind first, with Find Me boxes and without (C-284).
    @Test(arguments: [false, true])
    func addressesAreReadWithTheirKind(findMe: Bool) async throws {
        // Arrange
        let model = AccountFormModel(facts: try Self.facts { facts in
            facts.contacts = .listed([Self.email, Self.phone], kinds: [Self.email: .email, Self.phone: .phone])
            facts.findMe = findMe ? FindMeFacts(server: "vector.im", boxes: [Self.email: .checked, Self.phone: .checked]) : nil
        }) { _ in }

        // Act
        let form = await HostedForm(model)
        let labels = await form.labels { labels in labels.contains { $0.hasPrefix(AccountFormCopy.phoneKind + ", ") } }
        form.close()

        // Assert
        #expect(labels.contains { $0.hasPrefix(AccountFormCopy.emailKind + ", ") && $0.contains(Self.email) }, "\(labels)")
        #expect(labels.contains { $0.hasPrefix(AccountFormCopy.phoneKind + ", ") && $0.contains(AccountFormCopy.shown(Self.phone, kind: .phone)) }, "\(labels)")
    }
}

/// Account Information hosted in a window of its own that is never shown, read as VoiceOver reads it.
@MainActor
private struct HostedForm {
    /// The window.
    let window: NSWindow
    /// The form's host.
    let host: NSView
    /// The most main-queue turns a read waits for SwiftUI to draw the state it expects.
    static let turns = 200

    /// The form of `model`, laid out at Settings' width, its accessibility tree built.
    init(_ model: AccountFormModel) async {
        let host = NSHostingView(rootView: AccountInformationTab(model: model, settings: nil))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 1_200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 640, height: 1_200))
        host.layoutSubtreeIfNeeded()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        self.window = window
        self.host = host
    }

    /// The labels once one equals `expected`.
    func labels(showing expected: String) async -> [String] {
        await labels { $0.contains(expected) }
    }

    /// The labels and values of the tree once `done` holds for them, or after `turns` main-queue turns.
    func labels(until done: ([String]) -> Bool) async -> [String] {
        var found = nodes().flatMap(\.labels)
        for _ in 0..<Self.turns where !done(found) {
            await Self.turn()
            host.layoutSubtreeIfNeeded()
            found = nodes().flatMap(\.labels)
        }
        return found
    }

    /// The checkboxes' labels and values once `count` of them are drawn, or after `turns` main-queue turns.
    func checkboxes(count: Int) async -> [(label: String, value: String)] {
        var found: [(label: String, value: String)] = []
        for _ in 0..<Self.turns {
            found = nodes().filter { $0.role == "AXCheckBox" }.map { ($0.label, $0.value) }
            if found.count >= count {
                break
            }
            await Self.turn()
            host.layoutSubtreeIfNeeded()
        }
        return found
    }

    /// The screen frame of the element whose label or value is `text`, once it is drawn.
    func frame(of text: String) async -> CGRect? {
        _ = await labels(showing: text)
        return nodes().first { $0.labels.contains(text) }?.frame
    }

    /// Presses the button named `name` through its accessibility action, as VoiceOver does; whether it was found and
    /// pressed.
    func press(_ name: String) -> Bool {
        nodes().first { $0.role == "AXButton" && $0.labels.contains(name) }?.perform("AXPress") ?? false
    }

    /// Closes the window.
    func close() {
        window.close()
    }

    /// Every element of the window's tree.
    private func nodes() -> [AccessibilityElement] {
        guard let start = AccessibilityElement(window) else {
            return []
        }
        var found: [AccessibilityElement] = []
        SuiteDriverCommands.walk([start], depth: 60) { node in
            found.append(node.element)
            return true
        }
        return found
    }

    /// One turn of the main queue.
    private static func turn() async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { turn.resume() }
        }
    }
}
