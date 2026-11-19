internal import AppKit
internal import FabricPresentation
internal import FabricRichText
internal import FabricUI

/// The ways into Fabric for a link from inside the window (the owner's request of 2026-11-17): File › Open Link…, the
/// search field's "Go to message" row, and a link dropped on the window (`LinkDrop`). Each hands the parsed link to the entry a `matrix:` URI opened from another app
/// uses (`openLink`, the activation queue), so the landing is the same whichever way the link came in.
extension MainWindowController {
    /// File › Open Link…: asks for a link and opens it.
    func askForLinkToOpen() {
        guard let session else {
            return
        }
        session.ui.askForLinkToOpen(on: window) { [weak self] answer in
            guard case .open(let link) = answer else {
                return
            }
            self?.openPastedLink(link.link)
        }
    }

    /// Opens `link` through the entry `matrix:` URIs use, as the link text that call takes.
    func openPastedLink(_ link: MatrixLink) {
        guard let text = link.matrixURI else {
            return
        }
        let open = openLink
        tasks.spawn {
            await open(text)
        }
    }

    /// A link dropped on the window where no view inside takes the drag opens as Open Link… opens it; none is taken while
    /// a sheet is up on the window.
    func installLinkDrop(on window: ShellWindow) {
        shell.field.linkDrop = LinkDrop(refuses: { [weak window] in window?.isUnderSheet ?? true }) { [weak self] link in
            self?.openPastedLink(link.link)
        }
    }
}
