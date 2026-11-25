package import AppKit
internal import FabricComponents
internal import FabricStrings
package import SwiftUI

/// What the New Tag sheet's name allows (DESIGN 3.4.6, `tags.md`'s limit): nothing while the trimmed name is empty,
/// nothing while `u.` and the name pass 255 bytes in UTF-8, otherwise Add with the trimmed name.
nonisolated package enum NewTagName: Equatable, Sendable {
    /// Nothing but spaces.
    case empty
    /// `u.<name>` passes the limit.
    case tooLong
    /// The trimmed name Add writes.
    case ready(String)

    /// The most bytes a tag's key holds in UTF-8.
    package static let limit = 255

    /// What `typed` allows.
    package init(_ typed: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            self = .empty
        } else if ("u." + name).utf8.count > Self.limit {
            self = .tooLong
        } else {
            self = .ready(name)
        }
    }

    /// The name Add writes; nil while Add is disabled.
    package var name: String? {
        if case .ready(let name) = self { name } else { nil }
    }
}

/// New Tag… (DESIGN 3.4.6, [C67]): a 400 pt sheet titled "New Tag" with its close ×, one field labelled "Name" that has
/// the keyboard as the sheet opens, "This name is too long." under it in `metaText` while `u.<name>` passes 255 bytes,
/// and Cancel and the green Add, the default button, disabled while the name allows nothing. Return adds, Escape
/// cancels. No emoji button and no suggestions.
struct NewTagSheet: View {
    /// Adds the trimmed name.
    let add: (String) -> Void
    /// Cancel, the close × and Escape.
    let cancel: () -> Void
    /// The typed name.
    @State private var typed = ""
    /// Whether the field has the keyboard, for its focus edge.
    @State private var focused = false

    /// The sheet.
    var body: some View {
        let name = NewTagName(typed)
        FormSheet(L10n.sidebarNewTagTitle(), size: .naming, close: cancel) {
            LabeledSheetField(L10n.sidebarNewTagName()) {
                PrefsTextField(
                    label: L10n.sidebarNewTagName(), placeholder: L10n.sidebarNewTagPlaceholder(), text: $typed, focused: $focused,
                    takesFocus: true, submit: { NewTagName(typed).name.map(add) }, exit: cancel)
                .prefsField(focused: focused)
            }
            if name == .tooLong {
                PrefsText(L10n.sidebarNewTagTooLong(), role: .prefsHelp, colour: .fixed(.metaText))
            }
        } footer: {
            Button(L10n.sidebarNewTagCancel(), action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.sidebarNewTagCancel())
            Button(L10n.sidebarNewTagAdd()) { NewTagName(typed).name.map(add) }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.sidebarNewTagAdd()).disabled(name.name == nil)
        }
    }
}

/// The New Tag sheet for the window's form host.
@MainActor
extension FormHosting {
    /// New Tag…, whose Add hands `add` the trimmed name and whose Cancel, close × and Escape run `cancel`.
    package static func newTag(add: @escaping (String) -> Void, cancel: @escaping () -> Void) -> NSViewController {
        FormSheetHostingController(rootView: NewTagSheet(add: add, cancel: cancel), title: L10n.sidebarNewTagTitle())
    }
}
