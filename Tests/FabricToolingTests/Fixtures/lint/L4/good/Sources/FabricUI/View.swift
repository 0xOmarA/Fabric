import Foundation

/// Presentation code may use the wall clock and locale formatters.
func stamp() -> String { DateFormatter().string(from: Date()) + String(format: "%d", 1) }
