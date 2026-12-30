import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private final class LookCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

@Suite("Browser history waits for the welcome on Linux")
struct LinuxHistoryGateTests {
    private func withAssembly(_ step: OnboardingStep?, _ body: (WindowsSessionAssembly, BrowserHistorySites, LookCount, LinuxUIHost) async throws -> Void) async throws {
        let bench = try Bench(), host = LinuxUIHost(), looked = LookCount()
        defer { bench.end(); host.stop() }
        let folder = bench.store.fileURL.deletingLastPathComponent()
        let onboarding = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        if let step {
            var state = OnboardingState()
            state.currentStep = step
            try onboarding.save(state)
        }
        let sites = BrowserHistorySites(sources: { looked.add(); return [] }, isAllowed: { true }, waitsForSetup: true)
        let assembly = WindowsSessionAssembly(uiHost: host, overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, historySites: sites, defaults: bench.defaults)
        try await body(assembly, sites, looked, host)
    }

    @Test(arguments: [OnboardingStep.completed, .providers, nil] as [OnboardingStep?])
    func theHistoryIsReadOnStartupOnlyAfterTheWelcome(_ step: OnboardingStep?) async throws {
        try await withAssembly(step) { assembly, sites, looked, _ in
            _ = assembly.resolver
            await sites.rebuild()
            let shouldRead = step == .completed
            #expect((looked.value > 0) == shouldRead)
        }
    }

    @Test func finishingTheWelcomeInThisSessionStartsTheHistory() async throws {
        try await withAssembly(.providers) { assembly, sites, looked, host in
            let settings = WindowsSettings(assembly: assembly, host: host)
            _ = assembly.resolver
            await sites.rebuild()
            #expect(looked.value == 0)
            let outside = await settings.outside
            outside.setupFinished()
            await sites.rebuild()
            #expect(looked.value > 0)
        }
    }
}
