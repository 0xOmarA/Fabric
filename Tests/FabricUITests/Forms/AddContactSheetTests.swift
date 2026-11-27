import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricPresentation
import SwiftUI
import Testing

@testable import FabricUI

/// Account Information's Add email or phone sheet (3.24.2) as AppKit hosts it.
@MainActor
@Suite
struct AddContactSheetTests {
    /// A status line coming or going leaves the sheet's height as it is: the code page is as tall with no line, with
    /// "Resending…" and with a failure line, so Resend, Cancel and Verify stay where they were (V1N-6: the 420 pt sheet
    /// grew from 246 to 276 pt and moved its buttons down 30 pt).
    @Test func aStatusLineNeverChangesTheSheetsHeight() throws {
        // Arrange
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: nil, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let number = "+447700900123"
        let states: [ContactSheetState] = [
            .enterCode(.phone, address: number, problem: nil), .resending(.phone, address: number, via: .code),
            .enterCode(.phone, address: number, problem: "Unable to connect."),
        ]
        let proposed = CGSize(width: SheetShellSize.compact.width, height: 900)

        // Act
        let heights = states.map { state in
            let form = AccountFormModel(facts: facts) { _ in }
            form.showContactSheet(state)
            return NSHostingController(rootView: AddContactSheet(model: form, server: "example.org")).sizeThatFits(in: proposed).height
        }

        // Assert
        #expect(Set(heights).count == 1, "\(heights)")
    }
}
