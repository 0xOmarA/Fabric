import AppKit
import FabricComponents
import FabricPlatform
@testable import FabricUI
import Foundation
import Testing

/// About Fabric (C-419): beyond the icon, the name and the version, the copyright the app's Info.plist carries and
/// Acknowledgements…, which opens the notices of what Fabric ships that others made, each with its licence.
@MainActor
@Suite(.serialized)
struct AboutPanelTests {
    /// Mistake: About showed only the icon, 'Fabric' and its version: 0 copyright lines, 0 acknowledgements, 0 links.
    /// Fails if the app's Info.plist names no copyright, About does not show it, has no Acknowledgements… link, or the
    /// link's window leaves out the Lato typeface, the emoji data or WebRTC, or a licence.
    @Test func aboutShowsTheCopyrightAndOpensTheAcknowledgements() throws {
        // Arrange
        let template = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Packaging/Info.plist.template").standardized
        let plist = try String(contentsOf: template, encoding: .utf8)
        let copyright = try #require(Self.value(of: "NSHumanReadableCopyright", in: plist), "the Info.plist template names no copyright")
        let lines = AboutPanel.Lines(info: ["CFBundleName": "Fabric", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "7", "NSHumanReadableCopyright": copyright])
        let icon = try #require(NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil))

        // Act
        var presented: [NSWindow] = []
        let about = AboutPanel.window(lines, icon: icon) { presented.append($0) }
        defer { about.close() }
        let content = try #require(about.contentViewController?.children.first?.view)
        content.layoutSubtreeIfNeeded()
        let shown = content.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue)
        let link = try #require(content.subviews.compactMap { $0 as? ContentLinkButton }.first, "About has no link")
        link.performClick(nil)
        let notices = try #require(AboutPanel.acknowledgements(of: about), "Acknowledgements… opened no window")
        defer { notices.close() }
        let text = (notices.contentViewController?.children.first?.view as? ReferenceTextView)?.shownText ?? ""

        // Assert
        #expect(shown.contains(copyright), "\(shown)")
        #expect(link.title == "Acknowledgements…")
        #expect(content.bounds.contains(link.frame), "the link at \(link.frame) in \(content.bounds)")
        #expect(notices.title == "Acknowledgements")
        #expect(presented.count == 1 && presented.first === notices)
        for words in ["Lato", "SIL Open Font License", "Cal Henderson", "MIT License", "The WebRTC project authors", "Redistribution and use"] {
            #expect(text.contains(words), "the acknowledgements leave out '\(words)'")
        }
    }

    /// The string value of `key` in a property list's text.
    static func value(of key: String, in plist: String) -> String? {
        guard let start = plist.range(of: "<key>\(key)</key>") else { return nil }
        let rest = plist[start.upperBound...]
        guard let open = rest.range(of: "<string>"), let close = rest.range(of: "</string>") else { return nil }
        return String(rest[open.upperBound..<close.lowerBound])
    }
}
