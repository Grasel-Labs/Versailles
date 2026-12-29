import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// The mark of a voice too low belongs to the request that set it: no way of ending carries it to the next one.
@Suite("the mark of a voice too low dies with its request", .timeLimit(.minutes(1)))
struct WindowsVoiceTooLowMarkTests {
    private func makeAssembly() -> WindowsSessionAssembly {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
        return WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                      configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                      voicesFolder: folder)
    }

    private func markTooLow(_ assembly: WindowsSessionAssembly) {
        assembly.stateLock.withLock { assembly.voiceState.wasTooLow = true }
    }

    @Test(arguments: [false, true])
    func closingTheBarByHandDropsTheMark(interrupt: Bool) async {
        let assembly = makeAssembly()
        markTooLow(assembly)
        #expect(assembly.takeWasTooLow(), "the mark is there before the close")
        markTooLow(assembly)
        if interrupt { await assembly.interrupt() } else { await assembly.closeTheRequest() }
        #expect(!assembly.takeWasTooLow(), interrupt
                ? "an interruption leaves no mark for the next request"
                : "a close by hand leaves no mark for the next request")
    }

    @Test func theMarkSurvivesUntilItIsAsked() {
        let assembly = makeAssembly()
        markTooLow(assembly)
        #expect(assembly.takeWasTooLow(), "asked once, it answers and is gone")
        #expect(!assembly.takeWasTooLow(), "asked twice, it is gone")
    }
}
