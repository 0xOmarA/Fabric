package import AppKit

/// The Service "Open in Fabric" (the `NSServices` entry of `Packaging/Info.plist.template`): a link to a message, a
/// conversation or a person selected in any app opens in Fabric from that app's Services menu, and text or a link dropped
/// on Fabric's Dock icon arrives the same way, since the Dock hands a drop of text to the app's Service for it. The
/// Service reads only the pasteboard macOS hands it for that one request, never the general pasteboard, and hands its
/// text to the activation queue's entry for a link a person asked to open (`ActivationQueue.open(linkText:)`): a link
/// opens as a `matrix:` URI from another app does, and anything else is said on the window.
///
/// A bundle registers the provider only when its `Info.plist` declares the Service (`declares(in:)`): a test copy
/// carries none (`scripts/bundle-app.sh`'s `app_strip_suite_claims`), so it never answers a request meant for the
/// owner's Fabric.
///
/// ```swift
/// let service = LinkService { text in events.send(.openLink(text)) }
/// if LinkService.declares(in: .main) { NSApplication.shared.servicesProvider = service }
/// ```
@MainActor
package final class LinkService: NSObject {
    /// The `NSMessage` of the Service, the Objective-C name of `openLinkService(_:userData:error:)`.
    package static let message = "openLinkService"
    /// Where the text goes.
    private let open: @MainActor (String) -> Void

    /// A provider that hands each request's text to `open`.
    package init(open: @escaping @MainActor (String) -> Void) {
        self.open = open
    }

    /// Whether `bundle`'s `Info.plist` declares this Service, so the provider may answer for it.
    package static func declares(in bundle: Bundle) -> Bool {
        let services = bundle.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]] ?? []
        return services.contains { $0["NSMessage"] as? String == message }
    }

    /// The Service's request: the text on `pasteboard` (a URL first, then plain text) goes to the entry; a request with
    /// neither hands empty text, which the entry refuses on the window, so a Service run never ends without a word.
    @objc(openLinkService:userData:error:)
    package func openLinkService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        request(pasteboard)
    }

    /// One request of the Service, its text on `pasteboard` (`openLinkService(_:userData:error:)`, which macOS calls).
    package func request(_ pasteboard: NSPasteboard) {
        open(Self.text(on: pasteboard) ?? "")
    }

    /// The text of a Service request's pasteboard: its URL, else its plain text; nil with neither.
    package static func text(on pasteboard: NSPasteboard) -> String? {
        pasteboard.string(forType: .URL) ?? pasteboard.string(forType: .string)
    }
}
