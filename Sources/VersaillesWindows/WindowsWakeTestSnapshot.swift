import VersaillesCore
import VersaillesRuntime

/// What the Voice page shows of the listening for the name: its test, and what keeps it from running.
struct WindowsWakeTestSnapshot: Equatable, Sendable {
    var isTesting = false
    var canTest = false
    var test = WakeVoiceTest()
    var unavailability: WakeUnavailability?
    var downloadProgress: Double?
    var downloadProblem: WakeDownloadProblem?

    /// The Mac asks its spelling dictionary whether a word is ordinary. Windows has no
    /// equivalent shared dictionary, so only the app's own spoken vocabulary counts here.
    /// A proper name outside it may still be offered as another way to call the app.
    static func isCommonWord(_ word: String) -> Bool {
        let normalized = TextNormalizer.normalize(word)
        return WakeLexicon.standard.leadIns.contains(normalized)
            || WakeLexicon.standard.greetings.contains(normalized)
    }
}
