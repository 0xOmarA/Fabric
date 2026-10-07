/// The sentences of the app role's own surfaces (window states, the migration banner, the Export Logs sheet's chrome).
///
/// Like the copies of FabricUI's forms they are base-language text in one place; they carry no user content, so no
/// placeholder can disagree with a translation.
nonisolated package enum AppCopy {
    /// The window title.
    package static let windowTitle = "Fabric"
    /// The window while no account is signed in on this Mac.
    package static let noAccount = "No account is signed in on this Mac yet."
    /// The pane while the shown account has no room selected.
    package static let noRoomSelected = "Select a room to read its messages."
    /// The pane while the account's store cannot be read (C81).
    package static let storeUnavailable = "Fabric can't read this account's messages right now. Your data is unchanged; check Settings › Storage."
    /// The pane while the process could not be composed.
    package static let startupFailed = "Fabric couldn't open its data. Your data is unchanged. Export Logs from the Help menu to report this."
    /// The sidebar while the room list loads.
    package static let loadingRooms = "Loading rooms…"
    /// The banner of a running data migration.
    package static let migrationRunning = "Updating your messages for this version of Fabric. You can keep using Fabric meanwhile."
    /// The title of the Export Logs sheet's close button.
    package static let done = "Done"
    /// The title of the Settings window.
    package static let settingsTitle = "Settings"
    /// A Settings pane this window does not offer yet.
    package static let paneUnavailable = "These settings are not available in this version yet."
}
