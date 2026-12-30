import Foundation
import Testing

extension Trait where Self == ConditionTrait {
    /// Needs a window, a screen, real input or drawing. Off by default so CI runs only basic tests.
    static var graphical: Self {
        .enabled(
            if: TestEnvironment.graphical,
            "Graphical test: set VERSAILLES_GRAPHICAL_TESTS=1 (or pass --graphical to scripts/test.sh)."
        )
    }
}

/// Where the Mac tests run.
///
/// The shared `TestEnvironment.swift` is also compiled into `VersaillesWindowsTests` and `VersaillesLinuxTests`
/// so `.graphical` is declared once for all three targets.
enum TestEnvironment {
    /// True only when `VERSAILLES_GRAPHICAL_TESTS=1` asks for graphical tests.
    static let graphical = isGraphical(ProcessInfo.processInfo.environment)

    /// Running on CI (`CI` or `GITHUB_ACTIONS` defined).
    static let onCI = isCI(ProcessInfo.processInfo.environment)

    /// Ceiling of a wait for a test signal. Only a ceiling: the wait ends as soon as the signal comes. A CI machine
    /// can stall for seconds, so the ceiling there is higher; the checks after the wait do not change.
    static let signalWaitLimit: Duration = onCI ? .seconds(60) : .seconds(5)

    static func isCI(_ environment: [String: String]) -> Bool {
        environment["CI"] != nil || environment["GITHUB_ACTIONS"] != nil
    }

    static func isGraphical(_ environment: [String: String]) -> Bool {
        environment["VERSAILLES_GRAPHICAL_TESTS"] == "1"
    }
}

@Suite("Test environment")
struct TestEnvironmentTests {
    @Test func graphicalTestsAreOffUnlessAskedFor() {
        #expect(!TestEnvironment.isGraphical([:]))
        #expect(!TestEnvironment.isGraphical(["CI": "true"]))
        #expect(!TestEnvironment.isGraphical(["GITHUB_ACTIONS": "true"]))
        #expect(!TestEnvironment.isGraphical(["VERSAILLES_GRAPHICAL_TESTS": "0"]))
        #expect(TestEnvironment.isGraphical(["VERSAILLES_GRAPHICAL_TESTS": "1"]))
        #expect(TestEnvironment.isGraphical(["CI": "true", "VERSAILLES_GRAPHICAL_TESTS": "1"]))
    }
}
