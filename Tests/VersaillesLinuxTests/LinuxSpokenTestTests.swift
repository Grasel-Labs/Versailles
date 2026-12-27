import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// In the place of the model on this computer.
extension FakeSpeechToText: OnDeviceSpeechRecognizing {}

/// Opens nothing, counts what it was asked, and says that the Calculator opened.
private actor CalculatorHands: StepExecutor {
    private(set) var count = 0
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        count += 1
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero,
                                     openedApplication: AppRef(bundleID: "org.gnome.Calculator", name: "Calculadora", pid: 8), effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

private func words(_ text: String, final: Bool = true) -> Transcript {
    Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test")
}

/// The setup at its test by speaking: the app's own session and keys, with a microphone, a recognizer and hands that are not there.
private struct SetupTest {
    let bench: Bench, assembly: WindowsSessionAssembly, host = LinuxUIHost(), overlay = FakeOverlay(), hands = CalculatorHands()
    let microphone = SpokenMicrophone(), transport: MockHTTPTransport, folder: URL

    /// `hears`: nil for the recognizer the person chose, and not one of the test.
    init(hears: String? = "abre a Calculadora", saved: [ConfiguredProvider]? = nil, transport: MockHTTPTransport = MockHTTPTransport(),
         localOnly: Bool = false) async throws {
        self.transport = transport
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("spoken-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        let secrets = InMemorySecretStore()
        if let saved {
            try store.save(ProvidersConfiguration(providers: saved))
            for key in saved.compactMap(\.secretRef) { try await secrets.setSecret(Secret("chave-inventada"), for: key) }
        }
        if localOnly { try LocalOnlyChoice.set(true, in: OnboardingStateStore(fileURL: folder.appendingPathComponent("onboarding.json"))) }
        let assembly = WindowsSessionAssembly(uiHost: host, overlay: overlay, secrets: secrets, transport: transport,
                                              configurationStore: store, microphone: WindowsAudioInput(device: microphone.device))
        self.assembly = assembly
        bench = try Bench(languages: ["pt-BR"], saved: saved, secrets: secrets) {
            $0.microphone = { .granted }
            $0.computer = {
                HardwareInfo(chip: "Test", architecture: "x86_64", physicalMemoryBytes: 16 * 1_073_741_824, hasNeuralEngine: false,
                             osName: "Ubuntu", osVersion: OSVersion(major: 26, minor: 4, patch: 0))
            }
            $0.openCalculator = { await assembly.openCalculator() }
            $0.testBySpeaking(on: assembly)
        }
        assembly.join(bench.settings)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        if let hears {
            assembly.test.recognizer = FakeSpeechToText(script: [words("abre a", final: false), words(hears)])
        }
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.gnome.Calculator", path: "/usr/bin/true")])
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t")
        await settings.welcomeState.spokenPrepareTask?.value
        // With nobody to hear, the step says why instead of waiting.
        if assembly.hearsSpeech { try await shows(.waiting) }
    }

    var settings: WindowsSettings { bench.settings }
    var takes: Bool { settings.takesTheShortcut }
    func keys(_ phase: ShortcutPhase, at ms: UInt64 = 0) { assembly.heard(.shortcut(phase, at: 1_000_000_000 + ms * 1_000_000)) }
    func phase() async -> WindowsSpokenTestPhase { await settings.welcomeState.spokenPhase }
    func shows(_ expected: WindowsSpokenTestPhase, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await eventually("the page shows \(expected)", sourceLocation: sourceLocation) { await phase() == expected }
    }
    /// Held, with the person speaking.
    func holds() async throws {
        keys(.pressed)
        try await eventually("the microphone opens") { microphone.isOpen }
        microphone.hear([Int16](repeating: 12_000, count: 30), from: WindowsAudioInput.hostTimeNanos())
    }
    /// The words go out with the next piece of audio, and a real microphone never stops giving them.
    func showsTheWords(_ words: String) async throws {
        try await eventually("the words show") {
            microphone.hear([12_000], from: WindowsAudioInput.hostTimeNanos())
            return await phase() == .listening(words: words)
        }
    }
    func isClosed(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await eventually("the microphone closes", sourceLocation: sourceLocation) { !microphone.isOpen }
    }
    func says(_ text: String) async -> Bool { await SettingsLine.encode(settings.lines).contains(text) }
    var heardARequest: Bool { overlay.recordedStates().contains { $0.state == .listening } }

    func end() async {
        await assembly.stop()
        host.stop()
        bench.end()
        try? FileManager.default.removeItem(at: folder)
    }
}

@Suite("The setup's test by speaking", .timeLimit(.minutes(1))) struct LinuxSpokenTestTests {
    @Test func theWordsShowAsTheyAreSaidAndTheCalculatorOpens() async throws {
        let setup = try await SetupTest()
        try await setup.holds()
        try await setup.showsTheWords("abre a")
        #expect(await setup.says("“abre a”"))
        setup.keys(.released, at: 1_500)
        try await setup.shows(.opened)
        #expect(await setup.hands.count == 1)
        #expect(!setup.takes, "done, the shortcut asks again")
        #expect(!setup.heardARequest, "no request began by the shortcut")
        try await setup.isClosed()
        await setup.end()
    }

    @Test(arguments: ["welcome.back", "welcome.skip", "welcome.close", "window.closed", "welcome.demo"])
    func leavingTheStepClosesTheMicrophoneAndGivesTheShortcutBack(_ exit: String) async throws {
        let setup = try await SetupTest()
        #expect(setup.takes)
        try await setup.holds()
        await setup.bench.take(exit + "\t")
        await setup.settings.welcomeState.demoTask?.value
        try await setup.isClosed()
        if exit != "welcome.demo" {
            #expect(!setup.takes)
            setup.keys(.released, at: 2_000)
            setup.keys(.pressed, at: 3_000)
            try await eventually("the next press is a request") { await setup.assembly.currentSession()?.state == .listening }
        }
        await setup.end()
    }

    @Test func theLockedScreenClosesTheMicrophoneAndOpensNone() async throws {
        let setup = try await SetupTest()
        try await setup.holds()
        setup.assembly.heard(.personLeft)
        try await setup.isClosed()
        try await setup.shows(.waiting)
        let opens = setup.microphone.opens
        setup.keys(.released, at: 1_000)
        setup.keys(.pressed, at: 2_000)
        try await Task.sleep(for: .milliseconds(300))
        #expect(setup.microphone.opens == opens)
        #expect(await setup.phase() == .waiting)
        await setup.end()
    }

    @Test func aTapHearsNothing() async throws {
        let setup = try await SetupTest()
        try await setup.holds()
        setup.keys(.released, at: 80)
        try await setup.shows(.tapped)
        try await setup.isClosed()
        #expect(await setup.hands.count == 0)
        await setup.end()
    }

    @Test func somethingElseIsShownAndMayBeSaidAgain() async throws {
        let setup = try await SetupTest(hears: "abre a porta")
        for turn in 0..<2 {
            try await setup.holds()
            try await eventually("listening") { if case .listening = await setup.phase() { true } else { false } }
            setup.keys(.released, at: 1_500)
            try await setup.shows(.heardOther("abre a porta"))
            #expect(await setup.says("Entendi “abre a porta”."), "turn \(turn)")
            #expect(setup.takes)
        }
        #expect(await setup.hands.count == 0)
        await setup.end()
    }

    /// The menu asks for a request while the test listens: the microphone is one, and the request has it.
    @Test func aRequestTakesTheMicrophoneFromTheTest() async throws {
        let setup = try await SetupTest()
        try await setup.holds()
        setup.assembly.heard(.hotkeyPressed)
        try await eventually("the request listens") { await setup.assembly.currentSession()?.state == .listening && setup.microphone.isOpen }
        try await setup.shows(.waiting)
        await setup.end()
    }

    /// With a service for the voice and a key for it. Only the person who did not ask to stay on this computer sends it.
    @Test(arguments: [true, false]) func onTheLocalModeNothingLeaves(_ localOnly: Bool) async throws {
        var service = try #require(ProvidersConfiguration.presets(on: .linux).first { $0.type == .openAISpeech })
        (service.enabled, service.capabilities) = (true, [.speechToText, .audioInput])
        let address = try #require(URL(string: "https://voz.example.com"))
        service.baseURL = address
        let transport = MockHTTPTransport()
        let body = try JSONEncoder().encode(["text": "abre a porta"])
        transport.addResponse(HTTPResponse(statusCode: 200, body: body), for: address.appendingPathComponent("v1/audio/transcriptions"))
        let setup = try await SetupTest(hears: nil, saved: [service], transport: transport, localOnly: localOnly)
        if localOnly {
            // Asked all the same, it says why and opens nothing.
            #expect(await setup.assembly.beginSpokenTestListening(onWords: { _ in }) != nil)
            setup.keys(.pressed)
            setup.keys(.released, at: 1_500)
            try await Task.sleep(for: .milliseconds(300))
            #expect(setup.microphone.opens == 0)
        } else {
            setup.keys(.pressed)
            try await eventually("the microphone opens") { setup.microphone.isOpen }
            setup.microphone.hear([Int16](repeating: 12_000, count: 100), from: WindowsAudioInput.hostTimeNanos())
            setup.keys(.released, at: 1_500)
            try await setup.shows(.heardOther("abre a porta"))
        }
        #expect(transport.recordedRequests().isEmpty == localOnly)
        await setup.end()
    }
}

/// "Testar microfone", in Settings: the words this computer hears.
@Suite("The words of the microphone test", .timeLimit(.minutes(1))) struct LinuxMicrophoneWordsTests {
    private func page(_ recognizer: (any OnDeviceSpeechRecognizing)?, saved: [ConfiguredProvider]? = nil)
        async throws -> (Bench, WindowsSessionAssembly, SpokenMicrophone) {
        let microphone = SpokenMicrophone()
        let box = OSAllocatedUnfairLock<WindowsSessionAssembly?>(initialState: nil)
        let bench = try Bench(languages: ["pt-BR"], saved: saved) {
            $0.microphone = { .granted }
            $0.beginMicrophoneTest = { onLevel, onEnded in
                await box.withLock { $0 }?.beginMicrophoneTest(with: WindowsAudioInput(device: microphone.device), onLevel: onLevel, onEnded: onEnded)
                    ?? .failed
            }
            $0.stopMicrophoneTest = { await box.withLock { $0 }?.stopMicrophoneTest() }
        }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        box.withLock { $0 = assembly }
        assembly.voiceModels = bench.voice
        assembly.test.recognizer = recognizer
        assembly.join(bench.settings)
        await bench.settings.start()
        await bench.settings.show(welcome: false)
        return (bench, assembly, microphone)
    }

    private func heard(_ text: String) -> SettingsLine { .row("Ouvi", "“\(text)”") }

    @Test func theyShowWhileTheTestRunsAndAreNotKept() async throws {
        let (bench, assembly, microphone) = try await page(FakeSpeechToText(script: [words("abre a calculadora", final: false)]))
        defer { bench.end() }
        await bench.take("voice.micTest\t")
        try await eventually("the microphone opens") { microphone.isOpen }
        microphone.hear([Int16](repeating: 12_000, count: 30), from: WindowsAudioInput.hostTimeNanos())
        try await eventually("the words show") { await bench.settings.lines.contains(heard("abre a calculadora")) }
        await bench.take("voice.micTest\t")
        #expect(!microphone.isOpen)
        #expect(await !bench.settings.lines.contains(heard("abre a calculadora")))
        await bench.take("voice.micTest\t")
        #expect(await !bench.settings.lines.contains(heard("abre a calculadora")), "nothing of the last test")
        await bench.take("window.closed\t")
        await assembly.stop()
    }

    /// The page says that the audio of the test does not leave this computer.
    @Test func onlyTheModelOnThisComputerWritesItDown() async throws {
        var service = try #require(ProvidersConfiguration.presets(on: .linux).first { $0.type == .openAISpeech })
        (service.enabled, service.capabilities) = (true, [.speechToText, .audioInput])
        let (bench, assembly, _) = try await page(nil, saved: [service])
        defer { bench.end() }
        for key in [service.secretRef].compactMap({ $0 }) { try await bench.secrets.setSecret(Secret("chave-inventada"), for: key) }
        await assembly.start()
        #expect(assembly.hearsSpeech, "the service hears the requests")
        #expect(assembly.hearsTheMicrophoneTest == nil)
        try bench.voice.pretendToHave(.parakeet)
        #expect(assembly.hearsTheMicrophoneTest is ParakeetSentences)
        await assembly.stop()
    }
}
