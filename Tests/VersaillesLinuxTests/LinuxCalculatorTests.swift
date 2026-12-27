import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private struct EmptyDesktop: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "org.gnome.Shell", name: "GNOME", pid: 7), elements: [], capturedAt: Date()))
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}

/// Opens nothing, and says that `program` opened.
private struct HandsThatSayWhatOpened: StepExecutor {
    let program: String
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        ActionExecutionResult(step: step, outcome: .success, duration: .zero,
                              openedApplication: AppRef(bundleID: program, name: "Calculadora", pid: 8), effectApplied: true)
    }
    func resetInterruptState() async {}
    func stopMonitoring() {}
}

/// The button of the Shortcut page and of the welcome, by the app's own session.
@Suite struct LinuxCalculatorTests {
    @Test func onlyTheOneOfGnomeCounts() {
        #expect(CalculatorDemoResult.isCalculator("org.gnome.Calculator", on: .linux))
        for other in [nil, "", "Calculator", "org.example.Calculator", "com.apple.calculator"] {
            #expect(!CalculatorDemoResult.isCalculator(other, on: .linux))
        }
    }

    @Test(arguments: [("org.gnome.Calculator", CalculatorDemoResult.succeeded), ("org.example.Other", .actionFailed)])
    func theButtonSaysWhatOpened(_ program: String, _ expected: CalculatorDemoResult) async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EmptyDesktop(), executor: HandsThatSayWhatOpened(program: program))
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly([InstalledApp(displayName: "Calculator", bundleID: program, path: "/usr/bin/true", alternateNames: ["Calculadora"])])
        let result = await assembly.openCalculator()
        await assembly.stop()
        #expect(result == expected)
    }
}
