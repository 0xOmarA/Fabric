package import AppKit
internal import FabricVoIP

/// The device menus of the call window (ES 1.6.7): the camera's, a camera section whose entries pin the camera of the
/// next call, with the current choice checked, and the microphone's, which names the default microphone calls use.
///
/// The menu is rebuilt each time it opens, so a camera connected during the call appears and one that was
/// unplugged goes. Its target object owns the mapping from menu item to choice, and the items refer to it by
/// tag, because `NSMenuItem` actions can only name an Objective-C target and selector.
package final class CallDeviceMenu: NSObject {
    /// The cameras connected now.
    private let listing: any CameraListing
    /// The choice the menu edits.
    private let choice: CallDeviceChoice
    /// The choice each camera item stands for, by item tag.
    private var entries: [CameraChoice] = []

    /// A menu over `listing` that edits `choice`.
    package init(listing: any CameraListing, choice: CallDeviceChoice) {
        self.listing = listing
        self.choice = choice
    }

    /// The menu for the cameras connected now.
    package func makeMenu() -> NSMenu {
        entries = []
        let menu = NSMenu(title: CallStrings.more)
        menu.autoenablesItems = false
        let heading = NSMenuItem(title: CallStrings.cameraSection, action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(item(title: CallStrings.defaultCamera, choosing: .systemDefault))
        let cameras = listing.cameras()
        for camera in cameras {
            menu.addItem(item(title: camera.name, choosing: .pinned(uniqueID: camera.uniqueID)))
        }
        if cameras.isEmpty {
            let none = NSMenuItem(title: CallStrings.noCameras, action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        return menu
    }

    /// The microphone's menu, which its chevron opens (Slack's microphone split, `huddles/013`): its heading and the one
    /// entry, the system default checked. Audio input follows the Mac's default (`CallDeviceChoice`), so the entry is the
    /// choice in force and offers no other.
    package func makeMicrophoneMenu() -> NSMenu {
        let menu = NSMenu(title: CallStrings.chooseMicrophone)
        menu.autoenablesItems = false
        let heading = NSMenuItem(title: CallStrings.microphoneSection, action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        let entry = NSMenuItem(title: CallStrings.defaultMicrophone, action: nil, keyEquivalent: "")
        entry.state = .on
        entry.isEnabled = false
        menu.addItem(entry)
        return menu
    }

    /// One camera entry: checked while it is the current choice.
    private func item(title: String, choosing camera: CameraChoice) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.tag = entries.count
        item.state = choice.camera == camera ? .on : .off
        entries.append(camera)
        return item
    }

    /// Takes the camera of the chosen item for the next call.
    @objc private func pick(_ sender: NSMenuItem) {
        guard entries.indices.contains(sender.tag) else {
            return
        }
        choice.select(entries[sender.tag])
    }
}
