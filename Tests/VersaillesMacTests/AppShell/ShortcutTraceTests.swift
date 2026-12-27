import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

@Suite("The lines of the system log")
struct ShortcutTraceTests {
    @Test(arguments: ["step failed action=open-app reason=no app called 15 4111 1111 1111 1111", "step failed reason=4111111111111111", "session state=idle"])
    func areWrittenAsTheReportsWriteThem(line: String) {
        #expect(ShortcutTrace.kept(line, category: "shortcut") == PrivacyRedactor.recorded(line))
        #expect(!ShortcutTrace.kept(line, category: "shortcut").contains("1111"))
    }

    /// Off unless the owner of this Mac asks for them.
    @Test func theWordsAskedForStayAsHeard() {
        #expect(ShortcutTrace.kept("15 4111 1111 1111 1111", category: TranscriptDebugLog.category) == "15 4111 1111 1111 1111")
    }
}
