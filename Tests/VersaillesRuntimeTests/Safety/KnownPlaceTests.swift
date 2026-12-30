import Foundation
import Testing
@testable import VersaillesCore
@testable import VersaillesRuntime

/// A page of the settings or a folder of the app's own tables opens with no question, whoever spoke. Any other address asks as before.
@Suite("Opening a known place asks nobody")
struct KnownPlaceTests {
    private struct Apps: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            ["settings", "ajustes do sistema", "system settings"].contains(TextNormalizer.normalize(name))
                ? FastPathApplication(displayName: name, bundleID: "com.example.settings") : nil
        }
    }

    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    private static let maybeNobody: [RequestSpeaker] = [.anyone, .overheard, .loudspeaker]
    private let front = AppRef(bundleID: "com.example.mail", name: "Mail", pid: 41)

    /// The steps the app takes for `text` before any model.
    private func said(_ text: String, on system: HostSystem = .mac) async throws -> [ActionStep] {
        var config = FastPathConfig.default
        config.systemFolders = system == .mac ? FastPathConfig.macSystemFolders(home: FileManager.default.homeDirectoryForCurrentUser) : FastPathConfig.windowsSystemFolders
        let now = Date(timeIntervalSince1970: 0)
        let route = try await TurnRouterEngine(fastPath: FastPathEngine(config: config, appResolver: Apps(), system: system)).route(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .wakePhrase),
            context: RoutingContext(snapshot: nil, sessionOpen: true))
        switch route {
        case let .local(steps, _): return steps
        case let .planner(stream):
            var steps: [ActionStep] = []
            for try await case let .action(step) in stream { steps.append(step) }
            return steps
        default: return []
        }
    }

    /// `action`, when it is all that was asked for.
    private func only(_ action: Action) -> ActionStep {
        var step = ActionStep(id: UUID(), action: action, origin: .fastPath)
        step.isAllThatWasAsked = true
        return step
    }

    private func runs(
        _ asked: ActionStep, _ speaker: RequestSpeaker, origin: ActionOrigin = .fastPath, on system: HostSystem = .mac, choices: ConfirmationPreferences = .default,
        afterReadingTheScreen: Bool = false, request: String = "abre"
    ) async -> Bool {
        let store = InMemoryConfirmationPreferencesStore(choices)
        let snapshot = AccessibilitySnapshot(app: front, windowTitle: "Entrada", elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        var place = StepGateContext(snapshot: snapshot, focusedApp: front, screenTextInPrompt: origin == .planner || afterReadingTheScreen,
                                    userRequestText: request, turnID: UUID(), speaker: speaker)
        // The key of "a pasta Downloads" goes to the file manager that the step before it brought to the front.
        if case .press = asked.action { place.frontApplicationWasOpenedByThisRequest = true }
        var step = asked
        step.origin = origin
        return await SafetyStepGate.forTests(preferencesStore: store, system: system).evaluate(step: step, context: place) == .allow
    }

    @Test("said by anybody, over sound or not", arguments: [
        "abre os ajustes de som", "open Sound settings", "abre os ajustes de privacidade", "abre a pasta Imagens", "abre a pasta Músicas",
        "abre a pasta Filmes", "open the Pictures folder", "abre a pasta downloads", "abre os ajustes do sistema",
    ])
    func opensForAnybody(_ text: String) async throws {
        let steps = try await said(text)
        #expect(!steps.isEmpty, "\(text)")
        for step in steps { for speaker in Self.everybody { #expect(await runs(step, speaker), "\(text) \(speaker) \(step)") } }
    }

    @Test("the same on Windows", arguments: ["abre as configurações de som", "open Bluetooth settings", "abre a pasta downloads", "abre a pasta imagens"])
    func onWindows(_ text: String) async throws {
        let steps = try await said(text, on: .windows)
        #expect(!steps.isEmpty, "\(text)")
        for step in steps { for speaker in Self.everybody { #expect(await runs(step, speaker, on: .windows), "\(text) \(speaker) \(step)") } }
    }

    @Test func everyAddressOfTheTables() async throws {
        let addresses = FastPathConfig.macSettingsPages.values.map { "x-apple.systempreferences:" + $0 }
            + FastPathConfig.macSystemFolders(home: FileManager.default.homeDirectoryForCurrentUser).values
        for address in Set(addresses) {
            let url = try #require(URL(string: address))
            for speaker in Self.everybody { #expect(await runs(only(.openURL(url)), speaker), "\(address) \(speaker)") }
        }
    }

    /// The place is opened for what comes next, and who asked for that may be nobody of the house.
    @Test("a request for more than the opening asks first", arguments: [
        "abre os ajustes de privacidade e ativa o firewall", "open Privacy settings and turn on the firewall",
        "abre os ajustes de som e muda a saída para a TV", "open Sound settings and change the output to the TV",
        "abre a pasta Imagens e apaga a foto da praia", "open the Pictures folder and delete the beach photo",
    ])
    func moreThanTheOpening(_ text: String) async throws {
        let step = try #require(try await said(text).first, "\(text)")
        guard case .openURL = step.action else { Issue.record("\(text): \(step.action)"); return }
        for speaker in Self.everybody { #expect(await runs(step, speaker) == !Self.maybeNobody.contains(speaker), "\(text) \(speaker)") }
    }

    @Test func aStoredStepIsNeverAllThatWasAsked() throws {
        let page = try #require(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"))
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(only(.openURL(page)))).isAllThatWasAsked == false)
    }

    /// One more letter is another place.
    @Test("an address that is not of the tables still asks", arguments: [
        "x-apple.systempreferences:com.apple.Sound-Settings.extension?input", "x-apple.systempreferences:com.apple.Sound-Settings.extension#output",
        "x-apple.systempreferences:com.apple.Sound-Settings.extension/", "x-apple.systempreferences:", "x-apple.systempreferences:com.apple.Passwords-Settings.extension",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility", "X-APPLE.systempreferences:com.apple.Sound-Settings.extension",
        "ms-settings:sound", "shell:Downloads", "tel:+5511999999999", "mailto:ana@example.com", "sms:+5511999999999", "shortcuts://run-shortcut?name=Teste",
        "ssh://host.example", "example-app://open", "file:///tmp/", "file:///Users/someoneelse/Pictures/", "HOME/Pictures/Contas/", "HOME/Pictures", "HOME/Documents/", "HOME/",
    ])
    func otherAddresses(_ written: String) async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.absoluteString
        let url = try #require(URL(string: written.replacingOccurrences(of: "HOME/", with: home.hasSuffix("/") ? home : home + "/")))
        for speaker in Self.maybeNobody { #expect(await !runs(only(.openURL(url)), speaker), "\(written) \(speaker)") }
    }

    /// The same address, when it was not the grammar that wrote it.
    @Test(arguments: ["abre os ajustes de som", "abre a pasta Imagens"])
    func fromTheModelOrTheScreen(_ text: String) async throws {
        let step = try #require(try await said(text).first)
        for origin in [ActionOrigin.planner, .untrusted] {
            for speaker in Self.maybeNobody { #expect(await !runs(step, speaker, origin: origin), "\(text) \(origin) \(speaker)") }
        }
    }

    /// "Terminal e Ajustes do Sistema" counts for each of the pages too, and not for a folder. Only who had turned it on still has
    /// that line, so it is read here from what an older version saved.
    @Test func theLineOfTheSettingsHasTheLastWord() async throws {
        let choices = try saved(#"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","terminalAndSystemSettings"]}"#)
        let page = try #require(try await said("abre os ajustes de som").first), folder = try #require(try await said("abre a pasta Imagens").first)
        let onWindows = try #require(try await said("abre as configurações de som", on: .windows).first)
        for speaker in Self.everybody {
            #expect(await !runs(page, speaker, choices: choices), "\(speaker)")
            #expect(await !runs(onWindows, speaker, on: .windows, choices: choices), "\(speaker)")
            #expect(await runs(folder, speaker, choices: choices), "\(speaker)")
        }
    }

    /// Who never turned it on is not asked, whatever else is on: by default, saved by an older version, or every line there is now.
    @Test("no question without that line", arguments: [
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers"]}"#, #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","payOrBuy"]}"#,
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","payOrBuy","sendOrPublish"]}"#, #"{"asksBefore":[]}"#,
    ])
    func withoutThatLine(_ json: String) async throws {
        let choices = try saved(json)
        for (system, texts) in [(HostSystem.mac, ["abre os ajustes de som", "abre a pasta Imagens"]), (.windows, ["abre as configurações de som", "abre a pasta imagens"])] {
            for text in texts {
                for step in try await said(text, on: system) { for speaker in Self.everybody { #expect(await runs(step, speaker, on: system, choices: choices), "\(text) \(speaker)") } }
            }
        }
    }

    private func saved(_ json: String) throws -> ConfirmationPreferences { try JSONDecoder().decode(ConfirmationPreferences.self, from: Data(json.utf8)) }

    @Test func afterAModelReadTheScreen() async throws {
        for asks in [false, true] {
            let choices = ConfirmationPreferences(asksBefore: [], asksWithoutShortcut: asks)
            for text in ["abre os ajustes de som", "open Privacy settings", "abre a pasta Imagens"] {
                let step = try #require(try await said(text).first)
                for speaker in [RequestSpeaker.person, .caller, .anyone] {
                    for origin in [ActionOrigin.fastPath, .planner] {
                        #expect(await runs(step, speaker, origin: origin, choices: choices, afterReadingTheScreen: true, request: text), "\(text) \(speaker) \(origin) \(asks)")
                    }
                    #expect(await !runs(step, speaker, origin: .untrusted, choices: choices, afterReadingTheScreen: true, request: text))
                }
            }
        }
        let page = try #require(try await said("abre os ajustes de som").first)
        for speaker in [RequestSpeaker.overheard, .loudspeaker] {
            #expect(await !runs(page, speaker, afterReadingTheScreen: true))
        }
        #expect(await !runs(page, .anyone, origin: .planner, afterReadingTheScreen: true, request: "abre os ajustes de rede"))
        let asking = ConfirmationPreferences(asksBefore: [.terminalAndSystemSettings])
        #expect(await !runs(page, .anyone, choices: asking, afterReadingTheScreen: true, request: "abre os ajustes de som"))
    }

    /// Program URL schemes proposed by the model ask on the Mac whether or not the screen was read; the
    /// settings pages of the app's own table still open without a question.
    @Test func programSchemesFromTheModelAskWithAndWithoutScreenReading() async throws {
        let snapshot = AccessibilitySnapshot(app: front, windowTitle: "Entrada", elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        func decision(_ url: URL, request: String, screenWasRead: Bool) async -> StepGateDecision {
            var place = StepGateContext(snapshot: snapshot, focusedApp: front, screenTextInPrompt: screenWasRead,
                                        userRequestText: request, turnID: UUID(), speaker: .person)
            place.sensitiveFlows = []
            return await SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore(), system: .mac)
                .evaluate(step: ActionStep(id: UUID(), action: .openURL(url), origin: .planner), context: place)
        }
        for address in ["spotify:track:1", "shortcuts://run-shortcut?name=X", "tel:+5511999999999", "facetime:ana@example.com"] {
            let url = try #require(URL(string: address))
            for screenWasRead in [false, true] {
                let result = await decision(url, request: "abre", screenWasRead: screenWasRead)
                if case .confirm = result {} else { Issue.record("\(address), screen read \(screenWasRead), should ask: \(result)") }
            }
        }
        let settings = try #require(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"))
        for screenWasRead in [false, true] {
            let result = await decision(settings, request: "abre os ajustes de som", screenWasRead: screenWasRead)
            if case .confirm = result { Issue.record("settings, screen read \(screenWasRead), should not ask: \(result)") }
            if case .block = result { Issue.record("settings, screen read \(screenWasRead), should not be blocked: \(result)") }
        }
    }

    /// A local file that opens in a browser or leads elsewhere asks when the model proposes it; folders and
    /// ordinary documents still open, and the known places keep opening with no question.
    @Test func modelFileURLsAndCommonOpenRequests() async throws {
        let snapshot = AccessibilitySnapshot(app: front, windowTitle: "Entrada", elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        func decision(_ action: Action, origin: ActionOrigin = .planner, request: String = "abre") async -> StepGateDecision {
            var place = StepGateContext(snapshot: snapshot, focusedApp: front, screenTextInPrompt: origin == .planner,
                                        userRequestText: request, turnID: UUID(), speaker: .person)
            place.sensitiveFlows = []
            return await SafetyStepGate.forTests(preferencesStore: InMemoryConfirmationPreferencesStore(), system: .mac)
                .evaluate(step: ActionStep(id: UUID(), action: action, origin: origin), context: place)
        }
        for ext in ["html", "svg", "fileloc", "webloc", "inetloc"] {
            let url = try #require(URL(string: "file:///tmp/sample.\(ext)"))
            let result = await decision(.openURL(url), request: "abre o arquivo")
            if case .confirm = result {} else { Issue.record("\(ext) should ask: \(result)") }
        }
        for (address, origin, request) in [
            ("file:///Users/ana/Downloads/", ActionOrigin.planner, "abre a pasta Downloads"),
            ("file:///Users/ana/Desktop/relatorio.pdf", .planner, "abre o PDF da área de trabalho"),
            ("x-apple.systempreferences:com.apple.Sound-Settings.extension", .fastPath, "abre os ajustes de som"),
            ("https://www.youtube.com/", .planner, "abre o site do YouTube"),
            ("mailto:ana@example.com", .fastPath, "manda um e-mail para a Ana"),
        ] {
            let url = try #require(URL(string: address))
            let result = await decision(.openURL(url), origin: origin, request: request)
            if case .confirm = result { Issue.record("\(request) should not ask: \(result)") }
            if case .block = result { Issue.record("\(request) should not be blocked: \(result)") }
        }
        for text in ["abre a pasta Downloads", "abre o PDF da área de trabalho", "abre os ajustes de som", "abre o site do YouTube", "manda um e-mail para a Ana"] {
            let steps = try await said(text)
            for step in steps {
                let result = await decision(step.action, origin: step.origin, request: text)
                if case .block = result { Issue.record("\(text) \(step.action) should not be blocked: \(result)") }
            }
        }
    }
}
