package import AppKit
internal import FabricComponents
package import FabricVoIP

/// The device menus show the system audio defaults and the effective camera for the next call.
///
/// The menu is rebuilt each time it opens, so a camera connected during the call appears and one that was
/// unplugged goes. Its target object owns the mapping from menu item to choice, and the items refer to it by
/// tag, because `NSMenuItem` actions can only name an Objective-C target and selector.
package final class CallDeviceMenu: NSObject {
    /// The cameras connected now.
    private let listing: any CameraListing
    /// The choice the menu edits.
    private let choice: CallDeviceChoice
    /// Sends the next-call choice to the host's shared preference.
    private let choose: (CameraChoice) -> Void
    /// The choice each camera item stands for, by item tag.
    private var entries: [CameraChoice] = []

    /// A menu over `listing` that edits `choice`.
    package init(listing: any CameraListing, choice: CallDeviceChoice, choose: ((CameraChoice) -> Void)? = nil) {
        self.listing = listing
        self.choice = choice
        self.choose = choose ?? choice.select
    }

    /// The menu for the cameras connected now.
    package func makeMenu() -> NSMenu {
        entries = []
        let menu = NSMenu(title: CallStrings.more)
        menu.autoenablesItems = false
        let cameras = listing.cameras()
        let effective: CameraChoice
        if case .pinned(let id) = choice.camera, !cameras.contains(where: { $0.uniqueID == id }) {
            effective = .systemDefault
        } else {
            effective = choice.camera
        }
        menu.addItem(Self.heading(CallStrings.cameraSection))
        menu.addItem(item(title: CallStrings.defaultCamera, choosing: .systemDefault, effective: effective))
        for (camera, title) in zip(cameras, CallCameraLabels.names(for: cameras)) {
            menu.addItem(item(title: title, choosing: .pinned(uniqueID: camera.uniqueID), effective: effective))
        }
        if effective != choice.camera {
            menu.addItem(CallMenuStatusRow.item(CallStrings.savedCameraDisconnected))
        }
        if cameras.isEmpty {
            menu.addItem(CallMenuStatusRow.item(CallStrings.noCameras))
        }
        return menu
    }

    /// The microphone's menu, which its chevron opens (Slack's microphone split, `huddles/013`): its heading and the one
    /// entry, the system default checked. Audio input follows the Mac's default (`CallDeviceChoice`), so the entry is the
    /// choice in force and offers no other.
    package func makeMicrophoneMenu() -> NSMenu {
        let menu = NSMenu(title: CallStrings.chooseMicrophone)
        menu.autoenablesItems = false
        microphoneStatus().forEach(menu.addItem)
        menu.addItem(CallMenuStatusRow.item(CallStrings.audioSettings))
        return menu
    }

    /// More adds the fixed audio statuses without offering a device selection the call cannot honor.
    package func makeMoreMenu() -> NSMenu {
        let menu = makeMenu()
        let audio = microphoneStatus() + [
            Self.heading(CallStrings.speakerSection),
            CallMenuStatusRow.item(CallStrings.defaultSpeaker, checked: true),
            CallMenuStatusRow.item(CallStrings.audioSettings),
            .separator(),
        ]
        for item in audio.reversed() { menu.insertItem(item, at: 0) }
        return menu
    }

    /// The title and selected state under both microphone placements.
    private func microphoneStatus() -> [NSMenuItem] {
        [Self.heading(CallStrings.microphoneSection), CallMenuStatusRow.item(CallStrings.defaultMicrophone, checked: true)]
    }

    /// A native section heading that never takes a click or the keyboard's highlight.
    private static func heading(_ title: String) -> NSMenuItem {
        let heading = NSMenuItem.sectionHeader(title: title)
        heading.isEnabled = false
        return heading
    }

    /// One camera entry, checked when it is the effective choice.
    private func item(title: String, choosing camera: CameraChoice, effective: CameraChoice) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.tag = entries.count
        item.state = effective == camera ? .on : .off
        entries.append(camera)
        return item
    }

    /// Takes the camera of the chosen item for the next call.
    @objc private func pick(_ sender: NSMenuItem) {
        guard entries.indices.contains(sender.tag) else {
            return
        }
        choose(entries[sender.tag])
    }
}

/// Both camera menus distinguish matching system names without displaying hardware identifiers.
nonisolated enum CallCameraLabels {
    /// Qualifies duplicates by a consistent ordinal regardless of the order a device list arrives in.
    static func names(for cameras: [CameraDescription]) -> [String] {
        let idsByName = Dictionary(grouping: cameras, by: \.name).mapValues { $0.map(\.uniqueID).sorted() }
        return cameras.map { camera in
            guard let ids = idsByName[camera.name], ids.count > 1, let index = ids.firstIndex(of: camera.uniqueID) else {
                return camera.name
            }
            return CallStrings.numberedCamera(camera.name, number: index + 1)
        }
    }
}
