package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricRichText

/// A timeline row's Copy (ES 1.8.5): the one file of the app role that takes a message's text out of its `UserText`
/// wrapper, to put it on a pasteboard the user asked for (lint L5, `scripts/reveal-allowlist.txt`).
///
/// The text is DC's plain projection for export (pills by their text, links by their address, lists and quotes as
/// lines), the same text the message's own selection copies as plain text.
///
/// ```swift
/// MessagePasteboard.copyText(of: item, to: .general)
/// ```
nonisolated package enum MessagePasteboard {
    /// Puts the text of `item` on `pasteboard`: a message's projected text, or the text of a message still being sent;
    /// rows without text leave the pasteboard as it was.
    @MainActor
    package static func copyText(of item: TimelineItem, to pasteboard: NSPasteboard) {
        guard let text = text(of: item) else {
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// The text Copy puts on the pasteboard for `item`, if it has any.
    package static func text(of item: TimelineItem) -> String? {
        switch item.content {
        case .message(let message):
            PlainProjection.text(of: message.document, for: .export, names: NoMentionNames()).revealForDisplay()
        case .outgoing(let echo):
            echo.body?.revealForDisplay()
        case .media, .location, .call, .verificationRequest, .poll, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable,
            .unsupported, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .fromUnverifiedDevice:
            nil
        }
    }
}
