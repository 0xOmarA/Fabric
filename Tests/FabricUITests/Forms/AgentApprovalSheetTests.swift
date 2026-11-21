import AppKit
import FabricComponents
import FabricUI
import SwiftUI
import Testing

/// The approval sheet of Settings › Agents (AA 4.5, 4.2; DESIGN.md 3.24.13) as AppKit hosts it: the icon it draws and
/// the file question, read from the sheet's own views, so a sheet that loses either fails here and not only its model.
@MainActor
@Suite
struct AgentApprovalSheetTests {
    /// A signed app's sheet draws the icon of the bundle Fabric measured, 48 pt square, and unsigned code's sheet draws
    /// the generic executable icon (AA 4.5): each sheet holds one icon view whose image is its approval's icon.
    @Test func sheetDrawsTheMeasuredIconAndTheGenericOneForUnsignedCode() throws {
        // Arrange
        let bundle = AgentAppIcon.bundle(Self.measuredBundle)
        let signed = Self.approval(icon: bundle, readOnlyTakesFiles: false, readAndSendTakesFiles: false)
        let unsigned = Self.approval(icon: .genericExecutable, readOnlyTakesFiles: false, readAndSendTakesFiles: false)

        // Act
        let signedSheet = Self.host(signed)
        let unsignedSheet = Self.host(unsigned)
        let signedIcons = Self.views(of: AgentAppIconImageView.self, in: signedSheet.view)
        let unsignedIcons = Self.views(of: AgentAppIconImageView.self, in: unsignedSheet.view)
        let drawnSigned = try Self.pixels(of: signedIcons.first?.image)
        let drawnUnsigned = try Self.pixels(of: unsignedIcons.first?.image)
        let measured = try Self.pixels(of: bundle.image(side: AgentApprovalSheet.iconSide))
        let generic = try Self.pixels(of: AgentAppIcon.genericExecutable.image(side: AgentApprovalSheet.iconSide))
        let frames = (signedIcons + unsignedIcons).map { signedSheet.view.convert($0.bounds, from: $0).size }
        let hidden = (signedIcons + unsignedIcons).map { $0.isHiddenOrHasHiddenAncestor || $0.isAccessibilityElement() }
        signedSheet.window.close()
        unsignedSheet.window.close()

        // Assert
        #expect(signedIcons.map(\.icon) == [bundle])
        #expect(unsignedIcons.map(\.icon) == [.genericExecutable])
        #expect(frames == [CGSize(width: 48, height: 48), CGSize(width: 48, height: 48)], "\(frames)")
        #expect(hidden == [false, false])
        #expect(measured != generic)
        #expect(drawnSigned == measured)
        #expect(drawnUnsigned == generic)
    }

    /// "Ask before sending files from this Mac" shows only at a scope where the agent's catalog offers a tool that takes
    /// files (AA 4.2): not at Read Only when only sending takes files, then once the Access pop-up is Read and Send, on;
    /// at Read Only too when reading takes files; never when no tool does.
    @Test func fileQuestionShowsOnlyAtAScopeWhoseToolsTakeFiles() throws {
        // Arrange
        let sendingTakesFiles = Self.host(Self.approval(icon: .genericExecutable, readOnlyTakesFiles: false, readAndSendTakesFiles: true))
        let readingTakesFiles = Self.host(Self.approval(icon: .genericExecutable, readOnlyTakesFiles: true, readAndSendTakesFiles: true))
        let noFiles = Self.host(Self.approval(icon: .genericExecutable, readOnlyTakesFiles: false, readAndSendTakesFiles: false))
        let readOnlyBefore = Self.fileQuestion(in: sendingTakesFiles)
        let readingAtReadOnly = Self.fileQuestion(in: readingTakesFiles)
        let noFilesAtReadOnly = Self.fileQuestion(in: noFiles)

        // Act
        try Self.chooseReadAndSend(in: sendingTakesFiles)
        try Self.chooseReadAndSend(in: noFiles)
        let readAndSendAfter = Self.fileQuestion(in: sendingTakesFiles)
        let noFilesAtReadAndSend = Self.fileQuestion(in: noFiles)
        for hosted in [sendingTakesFiles, readingTakesFiles, noFiles] {
            hosted.window.close()
        }

        // Assert
        #expect(readOnlyBefore.isEmpty)
        #expect(readAndSendAfter == [.on])
        #expect(readingAtReadOnly == [.on])
        #expect(noFilesAtReadOnly.isEmpty)
        #expect(noFilesAtReadAndSend.isEmpty)
    }

    /// An app bundle every Mac holds, whose icon is not the generic executable icon.
    static let measuredBundle = "/System/Applications/Calculator.app"

    /// A command-line agent's request sheet with `icon`, whose catalog takes files at the scopes given.
    static func approval(icon: AgentAppIcon, readOnlyTakesFiles: Bool, readAndSendTakesFiles: Bool) -> AgentApproval {
        AgentApproval(
            code: "K7Q-42F", icon: icon, title: AgentsCopy.approvalTitle("Claude Code"), lines: ["Signed by Anthropic PBC (Q6L2SF6YDW)"],
            warning: "Any program on this Mac that can run Claude Code gets this access.", needsAcknowledgement: true,
            accounts: [AgentApprovalAccount(id: "ava", name: "@ava:example.org")], readOnlySentence: "It can read your conversations.",
            readAndSendSentence: "It can read your conversations and send messages as you.", readOnlyTakesFiles: readOnlyTakesFiles,
            readAndSendTakesFiles: readAndSendTakesFiles)
    }

    /// The sheet of `approval` hosted in a borderless window that is never shown, laid out at its fitting size; the
    /// caller closes the window.
    static func host(_ approval: AgentApproval) -> HostedSheet {
        let host = NSHostingView(rootView: AgentApprovalSheet(approval: approval, failed: false) { _ in })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return HostedSheet(view: host, window: window)
    }

    /// The states of the sheet's "Ask before sending files from this Mac" checkboxes: none when it does not show it.
    static func fileQuestion(in hosted: HostedSheet) -> [NSControl.StateValue] {
        hosted.view.layoutSubtreeIfNeeded()
        return views(of: NSButton.self, in: hosted.view).filter { $0.accessibilityLabel() == AgentsCopy.askFiles }.map(\.state)
    }

    /// Chooses Read and Send in the sheet's Access pop-up (its one pop-up, Read Only first), as a click on its item does,
    /// and lays the sheet out again.
    static func chooseReadAndSend(in hosted: HostedSheet) throws {
        let selects = views(of: PrefsSelectButton.self, in: hosted.view)
        try #require(selects.count == 1 && selects.first?.itemTitles == AgentsCopy.scopes, "\(selects.map(\.itemTitles))")
        let access = try #require(selects.first)
        access.selectItem(at: 1)
        _ = access.sendAction(access.action, to: access.target)
        hosted.view.layoutSubtreeIfNeeded()
    }

    /// Every view of type `kind` under `root`, depth first.
    static func views<Kind: NSView>(of kind: Kind.Type, in root: NSView) -> [Kind] {
        root.subviews.flatMap { [$0].compactMap { $0 as? Kind } + views(of: kind, in: $0) }
    }

    /// `image` drawn into a 48 pt bitmap at the renderer's scale, as PNG bytes, so two images compare by what they draw;
    /// `nil` for no image.
    static func pixels(of image: NSImage?) throws -> Data? {
        guard let image else {
            return nil
        }
        let side = AgentApprovalSheet.iconSide
        let bitmap = try GalleryRenderer.blankBitmap(size: CGSize(width: side, height: side))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// A sheet hosted in its window.
@MainActor
struct HostedSheet {
    /// The hosting view.
    let view: NSView
    /// Its window.
    let window: NSWindow
}
