import AppKit
import FabricUI
import SwiftUI
import Testing

/// Text set through Accessibility (a password manager's fill, Voice Control, VoiceOver's value editing, an Accessibility
/// client by process id) is taken as an edit by every kind of field Fabric draws: what the field shows is what its form
/// holds, so a filled password enables Continue.
@MainActor
struct AccessibilityValueTests {
    /// Every `T` under `view`, in tree order.
    static func views<T: NSView>(_ type: T.Type, under view: NSView) -> [T] {
        view.subviews.flatMap { subview in [subview as? T].compactMap(\.self) + views(type, under: subview) }
    }

    /// A Settings sheet's password field (Create an Account, Change Password, the recovery key): a value set through
    /// Accessibility reaches the sheet's binding, as typing does.
    @Test func settingsSecureFieldTakesAValueSetThroughAccessibility() throws {
        // Arrange
        final class Box {
            var text = ""
        }
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsSecureInput("New password", text: binding, content: .newPassword).frame(width: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 80))
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(NSSecureTextField.self, under: host).first, "no AppKit secure field in the input")

        // Act
        field.setAccessibilityValue("correct horse battery staple")
        window.close()

        // Assert
        #expect(box.text == "correct horse battery staple")
        #expect(field.accessibilityLabel() == "New password" || field.cell?.accessibilityLabel() == "New password")
    }

    /// A Settings sheet's password field (Create an Account, Change Password, the recovery key) typed as an assistive
    /// application types out of process: its element is the field's cell, and both a value set on it and text inserted at
    /// the field editor's selection reach the sheet's binding, as typing does.
    @Test func settingsSecureFieldTakesWhatAClientTypesIntoItsCell() throws {
        // Arrange
        final class Box {
            var text = ""
        }
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsSecureInput("New password", text: binding, content: .newPassword).frame(width: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 80))
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(NSSecureTextField.self, under: host).first, "no AppKit secure field in the input")
        let element = try #require(field.cell as AnyObject?)

        // Act
        let settable = ClientRequests.settable(element, "AXSelectedText")
        ClientRequests.set(element, "Abcdef1!", "AXValue")
        let byValue = box.text
        ClientRequests.set(element, "", "AXValue")
        window.makeFirstResponder(field)
        ClientRequests.set(element, "Abc", "AXSelectedText")
        ClientRequests.set(element, "def1!", "AXSelectedText")
        let byInsertion = box.text
        window.close()

        // Assert
        #expect(ClientRequests.value(element, "AXSubrole") as? String == "AXSecureTextField")
        #expect(settable)
        #expect(byValue == "Abcdef1!")
        #expect(byInsertion == "Abcdef1!")
    }

    /// The sign-in pages' password field (`SetupSecureInput`) is the element its view lists, and text a client inserts
    /// at its field editor's selection reaches the page as typing does; a limited field refuses an insertion past its
    /// limit and reports it.
    /// The other routes a client's typing can take into a Settings sheet's password field reach its binding too: the
    /// cell's own value and selected-text setters, and the field's selected-text setter. On 2026-11-16 the Create an Account sheet's fields stayed
    /// empty in the real app though the cell's legacy set (the test above) reached the binding.
    @Test func settingsSecureFieldTakesTextByEveryRoute() throws {
        // Arrange
        final class Box {
            var text = ""
        }
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsSecureInput("New password", text: binding, content: .newPassword).frame(width: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 80))
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(AccessibleSecureField.self, under: host).first, "no AppKit secure field in the input")
        let cell = try #require(field.cell as? AccessibleSecureFieldCell)

        // Act
        cell.setAccessibilityValue("Abcdef1!")
        let byCellValue = box.text
        cell.setAccessibilityValue("")
        window.makeFirstResponder(field)
        cell.setAccessibilitySelectedText("Abc")
        field.setAccessibilitySelectedText("def1!")
        let byInsertions = box.text
        window.close()

        // Assert
        #expect(byCellValue == "Abcdef1!")
        #expect(byInsertions == "Abcdef1!")
    }

    /// The route row A7 measured in the real app (2026-11-16): the field being edited, a client's text inserted through
    /// the field's selected-text setter, and the field editor taking it without reporting a change. The form is told all
    /// the same, as typing tells it, and its binding holds the text.
    @Test func anInsertionTheEditorDoesNotReportReachesTheForm() throws {
        // Arrange
        final class Box {
            var text = ""
        }
        let box = Box()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = NSHostingView(rootView: PrefsSecureInput("New password", text: binding, content: .newPassword).frame(width: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 80))
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(AccessibleSecureField.self, under: host).first, "no AppKit secure field in the input")
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let delegate = editor.delegate
        editor.delegate = nil

        // Act
        field.setAccessibilitySelectedText("Chosen-pw-1!")
        let held = box.text
        editor.delegate = delegate
        window.close()

        // Assert
        #expect(held == "Chosen-pw-1!")
    }

    @Test func setupSecureFieldTakesAnInsertionWithinItsLimit() throws {
        // Arrange
        final class Heard: NSObject, NSTextFieldDelegate {
            var texts: [String] = []
            func controlTextDidChange(_ notification: Notification) {
                texts.append((notification.object as? NSTextField)?.stringValue ?? "?")
            }
        }
        let heard = Heard()
        var refused: [RefusedEntry] = []
        let password = SetupSecureInput()
        let limited = SetupSecureInput()
        limited.entryLimit = EntryLimit(characters: 4) { refused.append($0) }
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = content
        for (index, field) in [password, limited].enumerated() {
            field.frame = CGRect(x: 10, y: 10 + 30 * CGFloat(index), width: 200, height: 24)
            field.delegate = heard
            content.addSubview(field)
        }
        let listed = content.accessibilityChildren()?.compactMap { $0 as AnyObject } ?? []

        // Act
        window.makeFirstResponder(password)
        ClientRequests.set(password.cell as AnyObject, "hunter2!", "AXSelectedText")
        window.makeFirstResponder(limited)
        ClientRequests.set(limited.cell as AnyObject, "too long", "AXSelectedText")
        let limitedText = limited.stringValue
        window.close()

        // Assert
        #expect(listed.contains { $0 === password.cell })
        #expect(heard.texts == ["hunter2!"])
        #expect(limitedText.isEmpty)
        #expect(refused == [.tooLong(characters: 8)])
    }

    /// A form's text box (a sheet's name, Browse Public Rooms' search): a value set through Accessibility while another
    /// field has the focus reaches the form as an edit.
    @Test func formTextBoxTakesAValueSetThroughAccessibility() {
        // Arrange
        let box = FormTextBox(placeholder: "Name")
        var edits: [String] = []
        box.onChange = { edits.append($0) }

        // Act
        box.field.setAccessibilityValue("Design Review")

        // Assert
        #expect(box.text == "Design Review")
        #expect(edits == ["Design Review"])
    }
}

/// The audit reads a table as AppKit serves it to an assistive application out of process: the rows, each the row view
/// as its cell. A row view that is an element itself, or names itself, is flagged (`elementIsTableCell`: its press
/// answers failure out of process and it reads its name twice); the same row reading through a `RowPressTarget` passes,
/// and its target is reached.
@MainActor
struct TableCellAuditTests {
    /// One row view that draws itself: an element named "First" when `asElement`, else read through its target.
    final class Row: NSTableRowView {
        /// The target, when the row reads through one.
        let target = RowPressTarget()

        /// A row reading as an element itself, or through its target.
        init(asElement: Bool) {
            super.init(frame: .zero)
            if asElement {
                setAccessibilityElement(true)
                setAccessibilityRole(.row)
                setAccessibilityLabel("First")
            } else {
                target.install(in: self)
                target.read = { "First" }
                target.press = { true }
            }
        }

        /// Rows are built in code only.
        required init?(coder: NSCoder) {
            nil
        }
    }

    /// A one-row table whose rows read as `asElement` says.
    final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// Whether the row view is an element itself.
        let asElement: Bool

        /// A source of such rows.
        init(asElement: Bool) {
            self.asElement = asElement
        }

        /// One row.
        func numberOfRows(in tableView: NSTableView) -> Int {
            1
        }

        /// The row view.
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            Row(asElement: asElement)
        }

        /// No cell views.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            nil
        }
    }

    /// The findings and the elements of a window holding such a table, laid out.
    static func audit(asElement: Bool) -> AccessibilityAuditReport {
        let source = Source(asElement: asElement)
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
        table.headerView = nil
        table.setAccessibilityLabel("Rows")
        table.dataSource = source
        table.delegate = source
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = table
        table.reloadData()
        window.layoutIfNeeded()
        table.layoutSubtreeIfNeeded()
        let report = AccessibilityAudit.audit(window.contentView)
        window.close()
        return withExtendedLifetime(source) { report }
    }

    /// The planted row view that is an element is flagged; the row read through its target passes and is reached.
    @Test func aRowViewThatIsAnElementIsFlaggedAndItsTargetPasses() {
        // Arrange
        let kinds = (planted: true, fixed: false)

        // Act
        let planted = Self.audit(asElement: kinds.planted)
        let fixed = Self.audit(asElement: kinds.fixed)

        // Assert
        #expect(planted.findings.contains { if case .elementIsTableCell = $0 { true } else { false } }, "\(planted.findings)")
        #expect(fixed.findings.isEmpty, "\(fixed.findings)")
        #expect(fixed.elements.contains { $0.label == "First" && $0.role == .button }, "\(fixed.elements.map(\.label))")
    }
}

/// The reaction picker's grid lists its emoji as kept, named buttons, and is an element itself, so the parent each
/// emoji names is the element that lists it (out of process a grid that was no element had its emoji listed by the
/// scroll area around it).
@MainActor
struct ReactionGridAccessibilityTests {
    /// Every `EmojiGridView` under `view`.
    static func grids(under view: NSView) -> [EmojiGridView] {
        view.subviews.flatMap { subview in [subview as? EmojiGridView].compactMap(\.self) + grids(under: subview) }
    }

    /// The grid is a named group whose emoji are the same buttons on every listing, each naming the grid as its parent.
    @Test func gridIsTheParentItsEmojiName() throws {
        // Arrange
        let picker = EmojiPickerView(frequentlyUsed: ["👍"])
        let grid = try #require(Self.grids(under: picker).first)

        // Act
        let first = grid.accessibilityChildren() ?? []
        let again = grid.accessibilityChildren() ?? []
        let elements = first.compactMap { $0 as? NSAccessibilityElement }

        // Assert
        #expect(grid.isAccessibilityElement() && grid.accessibilityRole() == .group && grid.accessibilityLabel()?.isEmpty == false)
        #expect(elements.count > 100)
        #expect(zip(first, again).allSatisfy { ($0 as AnyObject) === ($1 as AnyObject) })
        #expect(elements.allSatisfy { ($0.accessibilityParent() as AnyObject?) === grid && $0.accessibilityRole() == .button && $0.accessibilityLabel()?.isEmpty == false })
    }
}

/// Elements of the app's own (no view) answer that they are enabled: `NSAccessibilityElement` answers false by
/// default, which VoiceOver reads as "dimmed" around controls that work (the rail's tab group "Views").
@MainActor
struct OwnElementsEnabledTests {
    /// A group, a pressable part and an emoji of the reaction grid are enabled.
    @Test func ownElementsAreEnabled() throws {
        // Arrange
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let member = NSButton(title: "Home", target: nil, action: nil)
        host.addSubview(member)
        let group = VoiceOverGroup(role: .tabGroup, label: "Views", host: host, members: [member])
        let part = PressableElement(label: "Grinning face", frame: NSRect(x: 0, y: 0, width: 10, height: 10), in: host) {}
        let picker = EmojiPickerView(frequentlyUsed: ["👍"])
        let emoji = try #require(ReactionGridAccessibilityTests.grids(under: picker).first?.accessibilityChildren()?.first as? NSAccessibilityElement)

        // Act
        let enabled = [group.isAccessibilityEnabled(), part.isAccessibilityEnabled(), emoji.isAccessibilityEnabled()]

        // Assert
        #expect(enabled == [true, true, true])
    }
}

/// Out of process every element is listed by the element it names as its parent: a group gathered into a host that is
/// no element names the host's own element parent (the details sheet's "Details Sections"), and the search scope's
/// chips are listed as their cells, which VoiceOver presses, each naming the scope control.
@MainActor
struct ParentNamesTheListerTests {
    /// A group in a host that is no element names the element around the host; in a host that is one, the host.
    @Test func groupNamesTheElementThatListsIt() {
        // Arrange
        let outer = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        outer.setAccessibilityElement(true)
        outer.setAccessibilityRole(.group)
        let host = NSView(frame: outer.bounds)
        host.setAccessibilityElement(false)
        outer.addSubview(host)
        let member = NSButton(title: "About", target: nil, action: nil)
        host.addSubview(member)
        let group = VoiceOverGroup(role: .tabGroup, label: "Details Sections", host: host, members: [member])
        let element = NSView(frame: outer.bounds)
        element.setAccessibilityElement(true)
        let named = VoiceOverGroup(role: .tabGroup, label: "Views", host: element, members: [])

        // Act
        _ = group.gather(host.accessibilityChildren())
        _ = named.gather(element.accessibilityChildren())

        // Assert
        #expect((group.accessibilityParent() as AnyObject?) === outer)
        #expect((named.accessibilityParent() as AnyObject?) === element)
    }

    /// The scope control lists its chips' cells, each naming the control as its parent.
    @Test func scopeChipsAreListedAsTheirCells() {
        // Arrange
        let scope = SearchScopeControl()

        // Act
        scope.show(labels: ["Everywhere", "In Design"], privateName: nil, selected: 0)
        let children = scope.accessibilityChildren() ?? []

        // Assert
        #expect(children.count == 2)
        #expect(children.allSatisfy { $0 is NSCell })
        #expect(children.allSatisfy { (($0 as? NSCell)?.accessibilityParent() as AnyObject?) === scope })
    }
}

/// The requests an assistive application's calls become inside the app (AppKit sends the element these messages for an
/// outside client's `AXUIElementSetAttributeValue` and the like), sent by selector as AppKit sends them.
@objc
@MainActor
private protocol ClientRequestSelectors {
    /// `accessibilityAttributeValue:`.
    @objc(accessibilityAttributeValue:) optional func clientValue(_ attribute: String) -> Any?
    /// `accessibilityIsAttributeSettable:`.
    @objc(accessibilityIsAttributeSettable:) optional func clientMaySet(_ attribute: String) -> Bool
    /// `accessibilitySetValue:forAttribute:`.
    @objc(accessibilitySetValue:forAttribute:) optional func clientSet(_ value: Any?, _ attribute: String)
}

/// An outside client's requests to an element.
@MainActor
enum ClientRequests {
    /// The client reads `attribute`.
    static func value(_ element: AnyObject, _ attribute: String) -> Any? {
        element.clientValue?(attribute) ?? nil
    }

    /// Whether the client may set `attribute`.
    static func settable(_ element: AnyObject, _ attribute: String) -> Bool {
        element.clientMaySet?(attribute) ?? false
    }

    /// The client sets `attribute` to `value`.
    static func set(_ element: AnyObject, _ value: Any, _ attribute: String) {
        element.clientSet?(value, attribute)
    }
}
