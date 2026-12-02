internal import AppKit
package import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricStrings
package import Foundation
package import SwiftUI

/// The terms an identity server asks the user to accept, as the terms sheet shows them (DESIGN 3.24.4, 3.17.4;
/// identity-service-api.md "Terms of service"): only the policies `m.accepted_terms` does not hold yet.
nonisolated package struct IdentityTermsShown: Sendable, Hashable {
    /// The identity server's name ("id.example.org").
    package let server: String
    /// The policies to accept, in the server's order.
    package let policies: [IdentityTermsPolicyShown]

    /// The terms of `server`.
    package init(server: String, policies: [IdentityTermsPolicyShown]) {
        self.server = server
        self.policies = policies
    }

    /// The terms the identity session's `request` asks for.
    package init(_ request: IdentityTermsRequest) {
        let server = request.server.serverName
        self.init(
            server: server,
            policies: request.policies.map {
                IdentityTermsPolicyShown(
                    id: IdentityTermsPolicyKey(server: server, policy: $0.id, version: $0.version),
                    name: $0.name.revealForDisplay(), url: URL(string: $0.url))
            })
    }
}

/// Policy identity survives duplicate translations and changes when the server or version changes.
nonisolated package struct IdentityTermsPolicyKey: Sendable, Hashable {
    /// The server offering the policy.
    package let server: String
    /// The stable ID in its offered map.
    package let policy: String
    /// The current version being acknowledged.
    package let version: String

    /// A policy's identity independent of its display name, link or language.
    package init(server: String, policy: String, version: String) {
        self.server = server
        self.policy = policy
        self.version = version
    }
}

/// One policy of the terms sheet.
nonisolated package struct IdentityTermsPolicyShown: Sendable, Hashable, Identifiable {
    /// The server's policy key and version.
    package let id: IdentityTermsPolicyKey
    /// The policy's name, the server's text.
    package let name: String
    /// Its page.
    package let url: URL?

    /// A policy named `name` at `url`.
    package init(id: IdentityTermsPolicyKey, name: String, url: URL?) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// The terms sheet (3.24.4, 3.17.4; Slack's checkbox gate, `states/049`), a [C67] sheet 420 pt wide titled "Terms of
/// id.example.org": each policy as a checkbox row with its name, and under it a link that opens the policy in the
/// default browser (`PrefsQuietLink`: underlined while hovered, the pointing hand, the first click); Not Now and Agree, the default button, enabled once every box is ticked. Agree accepts every listed
/// policy; Not Now ends the feature that asked.
struct IdentityTermsSheet: View {
    /// The terms.
    let terms: IdentityTermsShown
    /// Agree.
    let agree: () -> Void
    /// Not Now and the close ×.
    let decline: () -> Void
    /// The ticked policies.
    @State private var ticked: Set<IdentityTermsPolicyKey> = []
    /// Opens a policy's address, as SwiftUI's `Link` does.
    @Environment(\.openURL) private var openURL

    /// A sheet for `terms`.
    init(terms: IdentityTermsShown, agree: @escaping () -> Void, decline: @escaping () -> Void) {
        self.terms = terms
        self.agree = agree
        self.decline = decline
    }

    /// The sheet.
    var body: some View {
        let nameCounts = Dictionary(grouping: terms.policies, by: \.name).mapValues(\.count)
        let canAgree = AcknowledgementListLayout.allAgreed(terms.policies, selection: ticked)
        FormSheet(L10n.identityTermsTitle(server: terms.server), size: .compact, close: decline, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.declineIdentityTerms, perform: decline),
            SheetShortcutAction(SearchCallFileShortcuts.agreeIdentityTerms, enabled: canAgree, perform: agree),
        ]) {
            PrefsText(L10n.identityTermsBody(server: terms.server), role: .prefsBody, colour: .fixed(.bodyText))
            AcknowledgementList(terms.policies, selection: $ticked) { policy, accepted in
                let name = nameCounts[policy.name, default: 0] > 1
                    ? "\(policy.name) (\(policy.id.policy), v\(policy.id.version))" : policy.name
                PrefsCheckboxRow(name, isOn: accepted)
                if let url = policy.url {
                    PrefsQuietLink(L10n.identityTermsRead(policy: name)) { openURL(url) }.fixedSize()
                        .padding(.leading, AcknowledgementListLayout.linkInset)
                }
            }
        } footer: {
            Button(L10n.identityTermsNotNow(), action: decline).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.identityTermsNotNow())
            Button(L10n.identityTermsAgree(), action: agree).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(L10n.identityTermsAgree()).disabled(!canAgree)
        }
    }
}

/// The terms sheet for hosts outside FabricUI (an AppKit sheet's hosting controller).
@MainActor
package enum IdentityTermsViews {
    /// The sheet for `terms`, whose Agree runs `agree` and whose Not Now and close × run `decline`.
    package static func sheet(_ terms: IdentityTermsShown, agree: @escaping () -> Void, decline: @escaping () -> Void) -> AnyView {
        AnyView(IdentityTermsSheet(terms: terms, agree: agree, decline: decline))
    }
}
