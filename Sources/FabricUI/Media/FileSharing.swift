package import AppKit
package import Foundation
package import UniformTypeIdentifiers

/// Makes the Share submenu over a file (DESIGN.md 3.26.3): the system's sharing services in the running app
/// (`SystemFileSharing`), a stand-in in tests, where nothing opens.
@MainActor
package protocol FileSharing {
    /// The Share item whose submenu offers the services that take a file like `file`; `file` produces its bytes only
    /// when a service asks for them, and is ended when the service is done or cancelled.
    func shareMenuItem(for file: SharedFile) -> NSMenuItem
}

/// A file a person may share, whose bytes exist only between a service asking for them and the service ending: for an
/// encrypted room's file, the decrypted copy is written when a service is chosen and asks for the file, never when the
/// menu is built or shown, and deleted as soon as the service is done or cancelled.
///
/// ```swift
/// let file = SharedFile(name: "plan.txt", type: .plainText, produce: { done in opener.open(entry) ... done(file) })
/// menu.addItem(sharing.shareMenuItem(for: file))
/// ```
@MainActor
package final class SharedFile {
    /// The name the service sees, made safe by the caller.
    package let name: String
    /// The file's type, by which the system chooses the services that take it.
    package let type: UTType
    /// Produces the file: calls its argument once with the produced file, or nil when it could not be produced.
    private let produce: @MainActor (@escaping @MainActor (ProducedFile?) -> Void) -> Void
    /// Where producing the file stands.
    package private(set) var state = SharedFileState.notAsked
    /// The callers waiting while the file is produced.
    private var waiting: [@MainActor (URL?) -> Void] = []

    /// A file named `name` of `type`, whose bytes `produce` makes when a service asks for them.
    package init(name: String, type: UTType, produce: @escaping @MainActor (@escaping @MainActor (ProducedFile?) -> Void) -> Void) {
        self.name = name
        self.type = type
        self.produce = produce
    }

    /// A service asks for the file: `ready` gets its local URL once produced (at once when it was already), or nil when it
    /// could not be produced or the sharing has ended.
    package func load(_ ready: @escaping @MainActor (URL?) -> Void) {
        switch state {
        case .produced(let file):
            ready(file.url)
        case .producing:
            waiting.append(ready)
        case .ended, .failed:
            ready(nil)
        case .notAsked:
            state = .producing
            waiting.append(ready)
            produce { [weak self] file in self?.produced(file) }
        }
    }

    /// The file was produced (or not): the waiting callers get it; a file produced after the sharing ended is removed at
    /// once.
    private func produced(_ file: ProducedFile?) {
        let callers = waiting
        waiting = []
        guard case .producing = state else {
            file?.remove()
            callers.forEach { $0(nil) }
            return
        }
        guard let file else {
            state = .failed
            callers.forEach { $0(nil) }
            return
        }
        state = .produced(file)
        callers.forEach { $0(file.url) }
    }

    /// The service is done or cancelled, or the menu closed without one: the produced file is removed, and a file still
    /// being produced is removed when it arrives. Ending twice does nothing more.
    package func end() {
        let previous = state
        state = .ended
        if case .produced(let file) = previous {
            file.remove()
        }
        let callers = waiting
        waiting = []
        callers.forEach { $0(nil) }
    }
}

/// Where producing a shared file stands.
@MainActor
package enum SharedFileState {
    /// No service asked for the file.
    case notAsked
    /// A service asked; the file is being fetched and decrypted.
    case producing
    /// The file is at its URL.
    case produced(ProducedFile)
    /// It could not be produced.
    case failed
    /// The service ended (done or cancelled); nothing of it is left.
    case ended

    /// Whether the file was ever asked for.
    package var asked: Bool {
        if case .notAsked = self {
            return false
        }
        return true
    }
}

/// A produced file: its local URL and how to remove it (a decrypted temporary copy is deleted; a cache file stays).
@MainActor
package struct ProducedFile {
    /// The file.
    package let url: URL
    /// Removes it.
    package let remove: @MainActor () -> Void

    /// A file at `url` that `remove` removes.
    package init(url: URL, remove: @escaping @MainActor () -> Void) {
        self.url = url
        self.remove = remove
    }
}

/// The system's Share submenu (`NSSharingServicePicker.standardShareMenuItem`) over an item provider whose file is
/// produced only when the chosen service loads it; the shared file ends when the service reports it shared or failed
/// (a cancel is a failure), or the picker reports that no service was chosen.
package struct SystemFileSharing: FileSharing {
    /// The system's sharing.
    package init() {}

    /// The system's Share item over `file`.
    package func shareMenuItem(for file: SharedFile) -> NSMenuItem {
        let session = ShareSession(file: file)
        let item = session.picker.standardShareMenuItem
        item.representedObject = session
        return item
    }
}

/// One Share menu's picker and the delegate of its services: it holds the shared file until the service ends.
@MainActor
package final class ShareSession: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    /// The shared file.
    package let file: SharedFile
    /// The item provider the services load the file from.
    package let provider: NSItemProvider
    /// The picker that makes the submenu.
    package let picker: NSSharingServicePicker

    /// A session over `file`.
    package init(file: SharedFile) {
        self.file = file
        let provider = NSItemProvider()
        provider.suggestedName = file.name
        provider.registerFileRepresentation(forTypeIdentifier: file.type.identifier, fileOptions: [], visibility: .all) { [weak file] completion in
            Task { @MainActor in
                guard let file else {
                    return completion(nil, false, CocoaError(.fileReadNoSuchFile))
                }
                file.load { url in
                    completion(url, false, url == nil ? CocoaError(.fileReadUnknown) : nil)
                }
            }
            return nil
        }
        self.provider = provider
        picker = NSSharingServicePicker(items: [provider])
        super.init()
        picker.delegate = self
    }

    /// The chosen service reports to this session.
    package func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? {
        self
    }

    /// No service was chosen: the file ends (it was never asked for).
    package func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service == nil {
            file.end()
        }
    }

    /// The service shared the file: its copy goes.
    package func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        file.end()
    }

    /// The service failed or was cancelled: its copy goes.
    package func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        file.end()
    }
}
