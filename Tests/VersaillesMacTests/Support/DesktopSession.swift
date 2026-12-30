import CoreGraphics
import Testing

/// What only a desktop session gives: somebody logged in at the screen of this Mac, even when the tests are started from
/// another one. A Mac with nobody there runs everything else. Graphical tests also require `.graphical`
/// (`VERSAILLES_GRAPHICAL_TESTS=1`).
enum DesktopSession {
    static let isPresent = CGSessionCopyCurrentDictionary() != nil

    static let screen = ConditionTrait.enabled(if: isPresent, "With no screen the app shows no pill, and refuses a question at once.")
    static let eventSource = ConditionTrait.enabled(if: isPresent, "macOS gives no private event source, so the driver makes no event.")
    static let clipboard = ConditionTrait.enabled(if: isPresent, "macOS keeps no clipboard, and an app that asks for it can be left waiting for good.")
    static let spelling = ConditionTrait.enabled(if: isPresent, "macOS starts no spelling service, so every word passes for an ordinary one.")
}
