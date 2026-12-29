import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// The Voice page says only what this system does.
@Suite struct LinuxVoicePageTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    private func assembly(_ bench: Bench, host: LinuxUIHost? = nil) -> WindowsSessionAssembly {
        let assembly = WindowsSessionAssembly(uiHost: host, overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, defaults: bench.defaults)
        assembly.voiceModels = bench.voice
        return assembly
    }

    @Test(arguments: ["pt-BR", "en-US"]) func itOffersNothingThatDoesNotWorkHere(_ language: String) async throws {
        let bench = try Bench(languages: [language]) {
            $0.microphone = { .granted }
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: "Ubuntu", osVersion: OSVersion(major: 26, minor: 4, patch: 0)) }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: false)
        await bench.take("wake.enabled\t1")
        let lines = await bench.settings.lines, ids = Set(lines.compactMap(\.id)), said = SettingsLine.encode(lines)
        #expect(ids.isDisjoint(with: ["sound.reduceNoise"]))
        #expect(ids.isSuperset(of: ["wake.enabled", "voice.micTest", "sound.lowers", "followUp.enabled"]))
        // Of the local mode, the words of the person and the memory.
        let (here, elsewhere) = language == "pt-BR"
            ? (["A voz pela internet também fica desligada.", "Valem na voz deste computador e na pela internet.", "após 60 segundos sem uso, a não ser com “Acionar pela voz” ligado", "recomendado para o seu PC", "mesmo a outra pessoa, pode ir com a tela ao modelo de texto. O resto é ignorado."], ["escolhidas à parte", "Só valem na voz deste computador", "5 minutos", "recomendado para este computador", "que diz se era para o Versailles"])
            : (["Voice over the internet is off too.", "Used by voice on this computer and over the internet.", "after 60 seconds idle, unless “Wake by voice” is on", "recommended for your PC", "even to somebody else, may go with the screen to the text model. The rest is ignored."], ["chosen separately", "Only the voice on this computer uses them", "5 minutes", "recommended for this computer", "which tells whether it was for Versailles"])
        for words in here { #expect(said.contains(words), "\(words)") }
        for words in elsewhere { #expect(!said.contains(words), "\(words)") }
    }

    /// To turn it on asks for the voice that is missing, with somebody here to have asked. No disk has room for this one.
    @Test func theNameWithNoVoiceToHearItSaysWhyItDidNotCome() async throws {
        let bench = try Bench(voices: [.huge]), host = LinuxUIHost(), own = assembly(bench, host: host)
        defer { bench.end() }
        let page = try Bench {
            $0.wakeTest = { await own.wakeTestSnapshot() }
            $0.wakeChanged = { settings in Task { await own.applyWake(settings) } }
        }
        defer { page.end() }
        await own.personReturned()
        await page.settings.show(welcome: false)
        #expect(await !page.settings.lines.contains { $0.id == "wake.retry" }, "the name is off")
        await page.take("wake.enabled\t1")
        try await eventually("it did not come") { await own.wakeTestSnapshot().downloadProblem != nil }
        await page.take("window.activated\t")
        let snapshot = await own.wakeTestSnapshot(), problem = try #require(snapshot.downloadProblem)
        #expect(problem == .noSpace)
        #expect(snapshot.unavailability == .speechModelNotInstalled && !snapshot.canTest)
        try await eventually("the page says it") {
            await page.settings.lines.contains(.status(.bad, WakeSettingsText.downloadProblem(problem, preferredLanguages: ["pt-BR"])))
        }
        #expect(await page.settings.lines.contains { $0.id == "wake.retry" })
        await own.stopWake()
        host.stop()
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aComputerWithNoMicrophoneIsNotToldToAllowOne(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.status(.plain, language == "pt-BR" ? "Nenhum microfone encontrado" : "No microphone found")))
        #expect(await !bench.settings.lines.contains { if case let .row(_, detail, _, _) = $0 { detail.contains("permissões") || detail.contains("permissions") } else { false } })
    }

    @Test(arguments: ["0", "1"]) func theSilentModeIsTheSameWhenTheAppOpensAgain(_ silent: String) async throws {
        let bench = try Bench(saved: [.jev()])
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("replies.silent\t\(silent == "1" ? "0" : "1")", "replies.silent\t\(silent)")
        #expect(assembly(bench).silentMode == (silent == "1"))
    }

    @Test(.timeLimit(.minutes(1))) func theTestShowsHowLoudItIsUntilThePersonStopsIt() async throws {
        let bench = try Bench(), microphone = FakeAudioInput(chunks: [AudioChunk(format: Self.format, data: Data(repeating: 0x20, count: 3_200), hostTimeNanos: 1)], staysOpen: true)
        defer { bench.end() }
        let assembly = assembly(bench)
        let (levels, level) = AsyncStream<Int>.makeStream(), (ends, end) = AsyncStream<Bool>.makeStream()
        #expect(await assembly.beginMicrophoneTest(with: microphone, onLevel: { level.yield($0) }, onEnded: { end.yield($0) }) == .started)
        #expect(await levels.first { $0 > 0 } != nil)
        #expect(microphone.stopCount() == 0)
        await assembly.stopMicrophoneTest()
        #expect(microphone.stopCount() > 0)
        #expect(await ends.first { _ in true } == false, "it is over, and nothing went wrong")
        #expect(await levels.first { _ in true } == 0)
    }

    @Test func aMicrophoneThatDoesNotOpenIsSaid() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = assembly(bench)
        #expect(await assembly.beginMicrophoneTest(with: NoMicrophone(), onLevel: { _ in }, onEnded: { _ in Issue.record("it never began") }) == .failed)
        #expect(await assembly.beginMicrophoneTest(with: FakeAudioInput(staysOpen: true), onLevel: { _ in }, onEnded: { _ in }) == .started)
        await assembly.stopMicrophoneTest()
    }

    /// Its files are here, and are not what they say.
    @Test(.timeLimit(.minutes(1))) func aVoiceThatDoesNotLoadIsOfferedAgain() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        let assembly = assembly(bench), engine = try #require(assembly.parakeetInUse())
        await #expect(throws: (any Error).self) { try await engine.read([0.1]) }
        while await bench.voice.damaged.isEmpty { await Task.yield() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.status(.bad, "Não deu para carregar esta voz. Os arquivos podem estar estragados.")))
        #expect(await bench.settings.lines.contains { $0.id == "voice.get:parakeet-v3" })
    }

    /// A session made before a voice was removed goes on asking for it: opened again, it would be told as damaged.
    @Test func aVoiceThatWasRemovedIsNotOpened() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = assembly(bench)
        #expect(assembly.parakeetInUse() == nil)
        try bench.voice.pretendToHave(.parakeet)
        #expect(assembly.parakeetInUse() != nil)
        await bench.voice.perform(.remove(WindowsVoiceModel.parakeet.id))
        let removal = await bench.voice.job
        await removal?.value
        #expect(!bench.voice.isInstalled(.parakeet))
        #expect(assembly.parakeetInUse() == nil)
        #expect(await bench.voice.damaged.isEmpty)
    }

    /// Two of them in the memory only made each request wait: the second reading never came in time.
    @Test(arguments: [WindowsVoiceModel.parakeet, .fluidPro]) func ofTwoVoicesOnlyTheChosenOneIsOpened(_ chosen: WindowsVoiceModel) async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = assembly(bench), other: WindowsVoiceModel = chosen.id == WindowsVoiceModel.parakeet.id ? .fluidPro : .parakeet
        for model in [chosen, other] { try bench.voice.pretendToHave(model) }
        await bench.voice.perform(.use(other.id))
        weak let before = assembly.parakeetInUse()
        #expect(before?.folder == bench.voice.folder(of: other))
        await bench.voice.perform(.use(chosen.id))
        #expect(assembly.parakeetInUse()?.folder == bench.voice.folder(of: chosen))
        // It may still be finding out that its files are empty.
        try await eventually("the one before leaves the memory") { before == nil }
    }
}

private final class NoMicrophone: AudioInput {
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { throw VersaillesError.providerUnavailable("no microphone") }
    func stop() async {}
}
