import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private struct OpenApps: FastPathApplicationResolving {
    static let names = ["Notas", "Mail", "Safari"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? { false }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

private let rules = RequestAtAPause(fastPath: FastPathEngine(appResolver: OpenApps()), applicationNames: { OpenApps.names }, locale: "pt-BR")

/// The rules, event by event.
@Suite("An order runs while the rest of the sentence is said")
struct OrdersWhileSaidTests {
    private let clock = ManualWakeClock()

    private func machine(inTheWindow: Bool = false) -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: inTheWindow, preferredLanguages: ["pt-BR"]),
            clock: clock, mayRunAlready: { rules.mayRunAlready(in: $0, after: $1) })
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        if inTheWindow {
            _ = machine.handle(.requestStarted)
            _ = machine.handle(.requestFinished)
        }
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_500))
        return machine
    }

    private func write(_ text: String, rest: Int = 150, to machine: inout WakeListeningMachine) -> [String] {
        _ = machine.handle(.transcript(text, isFinal: false))
        clock.advance(by: .milliseconds(rest))
        return ran(machine.handle(.tick))
    }

    private func ran(_ effects: [WakeEffect]) -> [String] {
        effects.compactMap { if case let .runWhileSaid(call) = $0 { call.request } else { nil } }
    }

    private func opened(_ effects: [WakeEffect]) -> WakeActivation? {
        effects.lazy.compactMap { if case let .openVoiceMode(call) = $0 { call } else { nil } }.first
    }

    private func end(_ text: String, in machine: inout WakeListeningMachine) -> WakeActivation? {
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        return opened(machine.handle(.transcript(text, isFinal: true)))
    }

    @Test("each once, by name and in the open window, and the listening goes on", arguments: [("Versailles, ", false), ("", true)])
    func eachOnce(name: String, inTheWindow: Bool) {
        var machine = machine(inTheWindow: inTheWindow)
        #expect(write(name + "abre o Notas", to: &machine).isEmpty)
        #expect(write(name + "abre o Notas e abre", to: &machine) == ["abre o Notas"])
        #expect(ran(machine.handle(.tick)).isEmpty)
        #expect(ran(machine.handle(.orderOver)).isEmpty)
        #expect(write(name + "abre o Notas e abre o Mail e escreve", to: &machine) == ["abre o Mail"])
        #expect(machine.state == .recognizing)
        let call = end(name + "abre o Notas e abre o Mail e escreve bom dia", in: &machine)
        #expect(call?.request == "abre o Notas e abre o Mail e escreve bom dia")
        #expect(call?.goesOnWith == "abre o Notas, abre o Mail" && call?.hadOrdersWhileSaid == true)
        #expect(call?.origin == (inTheWindow ? .openMicrophone : .wakePhrase))
    }

    /// Kept for later, it would run after a "não" said meanwhile.
    @Test("the next one is looked for once the one before is over, in what was said by then", arguments: [
        ("", ["abre o Mail"]), (" não", []),
    ])
    func oneAtATime(meanwhile: String, runs: [String]) {
        var machine = machine()
        #expect(write("Versailles, abre o Notas e abre", to: &machine) == ["abre o Notas"])
        #expect(write("Versailles, abre o Notas e abre o Mail e escreve", to: &machine).isEmpty)
        #expect(write("Versailles, abre o Notas e abre o Mail e escreve" + meanwhile, to: &machine).isEmpty)
        #expect(ran(machine.handle(.orderOver)) == runs)
        #expect(ran(machine.handle(.orderOver)).isEmpty)
        #expect(end("Versailles, abre o Notas e abre o Mail e escreve oi", in: &machine)?.goesOnWith == (["abre o Notas"] + runs).joined(separator: ", "))
    }

    @Test func wordsThatStillChangeRunNothing() {
        var machine = machine()
        #expect(write("Versailles, abre o Notas e abre", rest: 149, to: &machine).isEmpty)
        #expect(write("Versailles, abre o Mail e abre", rest: 149, to: &machine).isEmpty)
        clock.advance(by: .milliseconds(1))
        #expect(ran(machine.handle(.tick)) == ["abre o Mail"])
    }

    @Test("over a sound, or when nobody knows, everything waits for the end") func overSound() {
        var machine = machine()
        machine.isKnownToBeQuiet = false
        #expect(write("Versailles, abre o Notas e abre", to: &machine).isEmpty)
        let call = end("Versailles, abre o Notas e abre o Mail", in: &machine)
        #expect(call?.goesOnWith == nil && call?.hadOrdersWhileSaid == false)
    }

    @Test("words with no name run nothing") func noName() {
        var machine = machine()
        #expect(write("abre o Notas e abre", to: &machine).isEmpty)
    }

    /// In the open window, the rules for what is said without a name: only what the sentence begins with and is whole.
    @Test("in the open window, a placing or a volume order runs while the rest is said", arguments: [
        ("Coloca o Notas na esquerda", ["Coloca o Notas na esquerda"]),
        ("aumenta o volume", ["aumenta o volume"]),
        ("ah, abre o Notas", []),
    ])
    func inTheWindowStartsWhole(said: String, runs: [String]) {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, preferredLanguages: ["pt-BR"]),
            clock: clock, mayRunAlready: { rules.mayRunAlready(in: $0, after: $1) },
            mayRunInTheWindow: { rules.mayRunInTheOpenWindow(in: $0, after: $1) })
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_500))
        #expect(write(said, to: &machine) == runs)
    }

    /// What ran waits for its end, whatever the words look like later.
    @Test("the sentence always ends", arguments: ["eu falei que o Versailles abre o Notas e abre o Mail", ""])
    func alwaysEnds(final: String) {
        var machine = machine()
        #expect(write("Versailles, abre o Notas e abre", to: &machine) == ["abre o Notas"])
        #expect(machine.handle(.transcript("eu falei que o Versailles abre o Notas e abre o", isFinal: false)).isEmpty)
        #expect(machine.state == .recognizing)
        let call = end(final, in: &machine)
        #expect(call?.goesOnWith == "abre o Notas" && call?.request?.isEmpty == false)
    }

    @Test("the name read as something else in the end is no word of the request; a denial is", arguments: [
        ("Versátil, abre o Notas e abre o Mail", "abre o Notas e abre o Mail"), ("Ver sales abre o Notas e abre o Mail", "abre o Notas e abre o Mail"),
        ("Não, abre o Notas e abre o Mail", "Não, abre o Notas e abre o Mail"),
    ])
    func theNameMisread(final: String, request: String) {
        var machine = machine()
        #expect(write("Versailles, abre o Notas e abre", to: &machine) == ["abre o Notas"])
        #expect(end(final, in: &machine)?.request == request)
    }

    @Test func aRecognizerThatFailsEndsItWithWhatRan() {
        var machine = machine()
        _ = write("Versailles, abre o Notas e abre", to: &machine)
        let call = opened(machine.handle(.recognizerFailed))
        #expect(call?.request == "abre o Notas" && call?.goesOnWith == "abre o Notas")
    }

    @Test func withNoRuleNothingChanges() {
        var machine = WakeListeningMachine(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), clock: clock)
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        _ = machine.handle(.voiceStarted)
        #expect(write("Versailles, abre o Notas e abre", to: &machine).isEmpty)
    }
}
