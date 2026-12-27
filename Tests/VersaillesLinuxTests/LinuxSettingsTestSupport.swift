import Foundation
import VersaillesTestSupport
@testable import VersaillesLinux

/// What the tests of Settings shared with Windows find with another name here (`SettingsOnThisSystem.swift`).
enum Here {
    static let (keyC, keyF9, keyF10) = (99, 65_478, 65_479)
    static let notes = (portuguese: "Editor de Texto", english: "Text Editor")
    static let openInTheSystem = "Abrir no sistema"
    /// Where Foundation keeps what `UserDefaults` was told.
    static var preferences: String? { ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config" }

    static func says(_ text: String) -> String { onLinux(text) }
    /// The Trash has the same name on GNOME.
    static func foreignWords(in text: String) -> [String] { MacWords.found(in: text).filter { $0 != "Trash" } + ["Windows"].filter { text.contains($0) } }
    static func megabytes(_ model: WindowsVoiceModel) -> Int64 { model.downloadBytes / 1_000_000 }
}
