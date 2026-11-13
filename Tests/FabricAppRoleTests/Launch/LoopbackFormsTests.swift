import FabricAppRole
import FabricCore
import Foundation
import Testing

/// What the suite bundles' loopback browser reads on a page (`LoopbackForms`): the stand-in provider's account chooser,
/// tuwunel's approval form and a Continue link, however the link is written.
struct LoopbackFormsTests {
    /// The provider's chooser gives one form per account, each with its hidden fields and its submit button.
    @Test func theChoosersFormsCarryTheirFieldsAndButton() {
        // Arrange
        let page = """
            <form method="post" action="/google/decide"><input type="hidden" name="request" value="r1"><input type="hidden" \
            name="account" value="sub-ada"><button type="submit" name="decision" value="approve">Continue as Ada</button></form>
            <form method="post" action="/google/decide"><input type="hidden" name="request" value="r1"><button type="submit" \
            name="decision" value="deny" class="cancel">Cancel</button></form>
            """

        // Act
        let forms = LoopbackForms.forms(in: page)

        // Assert
        #expect(forms.map(\.action) == ["/google/decide", "/google/decide"])
        #expect(forms.first?.fields == [LoopbackFormField(name: "request", value: "r1"), LoopbackFormField(name: "account", value: "sub-ada")])
        #expect(forms.map(\.button) == [LoopbackFormField(name: "decision", value: "approve"), LoopbackFormField(name: "decision", value: "deny")])
    }

    /// tuwunel's bare Continue link and a link with attributes and a button inside both lead to their target, unescaped;
    /// a page whose links say something else has none.
    @Test func aContinueLinkIsFoundHoweverItIsWritten() {
        // Arrange
        let scheme = Channel.tests.bundleIdentifier
        let bare = #"<a href="\#(scheme):/oauth/callback?code=c&amp;state=s">Continue</a>"#
        let dressed = #"<p>Continue to sign in.</p><a class="primary-button" href="\#(scheme):/sso/callback?loginToken=t">\n  <button>Continue</button>\n</a>"#
        let other = #"<a href="/help">Help</a>"#

        // Act
        let links = [bare, dressed, other].map(LoopbackForms.continueLink(in:))

        // Assert
        #expect(links == [
            URL(string: "\(scheme):/oauth/callback?code=c&state=s"), URL(string: "\(scheme):/sso/callback?loginToken=t"), nil,
        ])
    }
}
