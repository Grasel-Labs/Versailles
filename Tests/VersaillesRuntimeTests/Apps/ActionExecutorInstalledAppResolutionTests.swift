import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

private struct TolerantOnlyResolver: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        FastPathApplication(displayName: "Google Chrome", bundleID: "com.google.Chrome")
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        nil
    }

    func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
}

@Suite("ActionExecutorInstalledAppResolution")
struct ActionExecutorInstalledAppResolutionTests {
    @Test func launchesResolvedBundleIDInsteadOfLocalizedDisplayName() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Senhas", bundleID: "com.apple.passwords", path: "/Applications/Passwords.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Senhas"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["com.apple.passwords"])
    }

    @Test func unresolvedOrAmbiguousNameFailsClosedInsteadOfOpeningAnotherApp() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Chrome", bundleID: "test.chrome", path: "/Applications/Chrome.app"),
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Chrome"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["test.chrome"])

        let missing = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Removed App"),
            origin: .fastPath
        )
        let missingOutcome = await executor.execute(missing)
        guard case .failed = missingOutcome else {
            Issue.record("Expected failure for unresolved application")
            return
        }
        #expect(applications.recordedOpenedApplications() == ["test.chrome"])
    }

    @Test func duplicateDisplayNamesOpenTheFirstInFixedOrderAndTellWhich() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Duplicate", bundleID: "test.second", path: "/Applications/Second.app"),
            InstalledApp(displayName: "Duplicate", bundleID: "test.first", path: "/Applications/First.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        // product decision (20/12/2026): no refusal, no question; the likeliest opens and the name says which.
        let named = catalog.resolveExactApplication(named: "Duplicate")
        #expect(named?.displayName == "Duplicate (/Applications/First.app)")
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: named?.displayName ?? ""),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["test.first"])

        // The other one is still reachable by its own label.
        let other = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Duplicate (/Applications/Second.app)"),
            origin: .fastPath
        )
        #expect(await executor.execute(other) == .success)
        #expect(applications.recordedOpenedApplications() == ["test.first", "test.second"])
    }

    @Test func baseProtocolCannotSilentlyUseTolerantResolution() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let resolver = TolerantOnlyResolver()
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: resolver,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "chrome"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        guard case .failed = outcome else {
            Issue.record("Expected exact-resolution requirement to fail closed")
            return
        }
        #expect(applications.recordedOpenedApplications().isEmpty)
    }

    @Test func unresolvedNameKeepsLegacyControllerBehavior() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Safari"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["Safari"])
    }

    @Test("A planner step asking for bloco de notas resolves to the same app as the local path on each system",
          arguments: [HostSystem.mac, .windows, .linux])
    func plannerBlocoDeNotasMatchesLocalPathOnEachSystem(_ system: HostSystem) async {
        let catalog: InstalledAppsCatalog
        let expectedBundleID: String
        switch system {
        case .mac:
            catalog = InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
                InstalledApp(displayName: "Editor de Texto", bundleID: "com.apple.TextEdit", path: "/System/Applications/TextEdit.app", alternateNames: ["TextEdit"]),
            ])
            expectedBundleID = "com.apple.Notes"
        case .windows:
            catalog = InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Notepad", bundleID: "notepad.exe", path: #"C:\Windows\System32\notepad.exe"#),
            ], aliases: FastPathConfig.windowsAppAliases)
            expectedBundleID = "notepad.exe"
        case .linux:
            let linuxAliases = AppNameMatcher.defaultAliases.filter { !$0.value.hasPrefix("com.apple.") }
            catalog = InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Editor de Texto", bundleID: "org.gnome.texteditor", path: "/usr/share/applications/org.gnome.TextEditor.desktop",
                             alternateNames: ["Bloco de notas", "Notepad", "meu bloco de notas", "app de notas"]),
            ], aliases: linuxAliases)
            expectedBundleID = "org.gnome.texteditor"
        }

        let applications = FakeApplicationController()
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: applications,
            accessibility: FakeAccessibilityReader(),
            applicationResolver: catalog,
            clock: RecordingClock(),
            system: system
        )
        let outcome = await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "bloco de notas"), origin: .planner))
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == [expectedBundleID])

        if system == .mac {
            #expect(await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "Editor de Texto"), origin: .planner)) == .success)
            #expect(await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "TextEdit"), origin: .planner)) == .success)
            #expect(applications.recordedOpenedApplications() == ["com.apple.Notes", "com.apple.TextEdit", "com.apple.TextEdit"])

            // Prefix/fuzzy names still fail closed.
            let prefix = await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "bloc"), origin: .planner))
            guard case .failed = prefix else { Issue.record("Expected prefix to fail closed"); return }
        }
    }

    @Test func exactBlocoDeNotasAppWinsOverNotasAliasInActionExecutor() async {
        let applications = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
            InstalledApp(displayName: "Bloco de Notas", bundleID: "com.example.notes", path: "/Applications/Bloco de Notas.app"),
        ])
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: applications,
            accessibility: FakeAccessibilityReader(),
            applicationResolver: catalog,
            clock: RecordingClock(),
            system: .mac
        )
        #expect(await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "bloco de notas"), origin: .planner)) == .success)
        #expect(applications.recordedOpenedApplications() == ["com.example.notes"])
    }
}
