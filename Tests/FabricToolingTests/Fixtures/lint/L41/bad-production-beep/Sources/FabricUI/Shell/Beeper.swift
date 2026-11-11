import AppKit

/// Beeps outside the alert-sounds part.
enum Beeper {
    /// AppKit's beep.
    static func beep() { NSBeep() }
    /// NSSound's.
    static func sound() { NSSound.beep() }
    /// A system sound.
    static func alert() { AudioServicesPlayAlertSound(4095) }
}
