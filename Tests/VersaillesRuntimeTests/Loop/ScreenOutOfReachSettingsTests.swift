import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Behind the lock, a system window or an unknown screen, nothing that changes the computer runs:
/// not a setting, which reaches no executor, and not a step of any other kind. What only speaks still speaks.
@Suite("With nobody able to see the screen, Versailles changes nothing", .timeLimit(.minutes(5)))
struct ScreenOutOfReachSettingsTests {
    private actor Calls {
        private(set) var volume: [Int] = []
        private(set) var brightness = 0
        private(set) var darkMode: [Bool] = []
        private(set) var wifi: [Bool] = []
        private(set) var shownSettings = 0
        func volume(_ value: Int) -> SettingResult { volume.append(value); return .changed }
        func bumpBrightness() -> SettingResult { brightness += 1; return .changed }
        func darkMode(_ value: Bool) -> SettingResult { darkMode.append(value); return .changed }
        func wifi(_ value: Bool) -> SettingResult { wifi.append(value); return .changed }
        func showSettings() -> Bool { shownSettings += 1; return true }
        func nothing() -> Bool { volume.isEmpty && brightness == 0 && darkMode.isEmpty && wifi.isEmpty && shownSettings == 0 }
    }

    private struct Bench {
        let calls = Calls()
        let executor = FakeStepExecutor()
        let voice = FakeVoiceIO()
        let overlay = LoopFakeOverlay()
        let coordinator: SessionCoordinator

        init(reason: ScreenOutOfReach?) {
            executor.unreachable.value = reason
            let calls = calls
            coordinator = SessionCoordinator(dependencies: .init(
                router: InvokedRouter(engine: TurnRouterEngine(settings: [.volume, .brightness, .darkMode, .wifi]),
                                      agent: .withoutProcessID, isOfOnePress: true, log: { _ in }),
                controls: SystemControls(
                    setVolume: { await calls.volume($0) },
                    setBrightness: { _ in await calls.bumpBrightness() },
                    setDarkMode: { await calls.darkMode($0) },
                    isWiFiOn: { true },
                    setWiFi: { await calls.wifi($0) },
                    showWiFiSettings: { await calls.showSettings() }),
                gate: SafetyStepGate.forTests(), executor: executor, observer: FakeObserver(),
                voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        }

        func shown() async -> [String] { await overlay.states.compactMap(\.1) }
    }

    private static let settingRequests = [
        "coloca o volume em 20 por cento", "aumenta o brilho", "ativa o modo escuro", "desliga o Wi-Fi", "liga o Wi-Fi",
        "set the volume to 20 percent", "increase the brightness", "turn on dark mode", "turn off Wi-Fi", "turn on Wi-Fi",
    ]

    /// A setting needs no screen to be read, so it used to change the computer unseen. Now it ends like any step:
    /// nothing is changed, no question is left waiting, and the reason is what the pill already says.
    @Test(arguments: settingRequests, ScreenOutOfReach.allCases)
    func aSettingChangesNothingBehindTheScreen(_ words: String, _ reason: ScreenOutOfReach) async {
        let bench = Bench(reason: reason)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.asked(words))
        #expect(await bench.calls.nothing())
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.overlay.confirmationRequests.isEmpty)
        #expect(await bench.shown().contains(reason.message()))
        #expect(await bench.voice.spokenTexts == (reason == .locked ? [] : [reason.message()]))
        await bench.coordinator.stop()
    }

    /// With the screen reachable, the same words change exactly what they changed before.
    @Test(arguments: settingRequests)
    func aSettingOnAReachableScreenIsAsBefore(_ words: String) async {
        let bench = Bench(reason: nil)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.asked(words))
        let expected: (volume: [Int], brightness: Int, dark: [Bool], wifi: [Bool]) = switch words {
        case "coloca o volume em 20 por cento", "set the volume to 20 percent": ([20], 0, [], [])
        case "aumenta o brilho", "increase the brightness": ([], 1, [], [])
        case "ativa o modo escuro", "turn on dark mode": ([], 0, [true], [])
        case "desliga o Wi-Fi", "turn off Wi-Fi": ([], 0, [], [false])
        case "liga o Wi-Fi", "turn on Wi-Fi": ([], 0, [], [true])
        default: ([], 0, [], [])
        }
        #expect(await bench.calls.volume == expected.volume, "\(words)")
        #expect(await bench.calls.brightness == expected.brightness, "\(words)")
        #expect(await bench.calls.darkMode == expected.dark, "\(words)")
        #expect(await bench.calls.wifi == expected.wifi, "\(words)")
        #expect(await bench.calls.nothing() == false)
        let shown = await bench.shown()
        #expect(shown.contains(reasonNeverShown) == false)
        await bench.coordinator.stop()
    }

    private var reasonNeverShown: String { ScreenOutOfReach.locked.message() }

    /// The lock arrives while the Wi-Fi warning is being said: the change itself is still checked, right before it.
    @Test(arguments: ScreenOutOfReach.allCases)
    func lockingDuringTheWiFiWarningStillChangesNothing(_ reason: ScreenOutOfReach) async {
        let calls = Calls(), executor = FakeStepExecutor(), voice = FakeVoiceIO(), overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(settings: [.wifi]), agent: .withoutProcessID, isOfOnePress: true, log: { _ in }),
            controls: SystemControls(
                isWiFiOn: { executor.unreachable.value = reason; return true },
                setWiFi: { await calls.wifi($0) },
                showWiFiSettings: { await calls.showSettings() }),
            gate: SafetyStepGate.forTests(), executor: executor, observer: FakeObserver(),
            voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("desliga o Wi-Fi"))
        let asked = await calls.wifi.isEmpty, opened = await calls.shownSettings == 0
        #expect(asked && opened)
        #expect(await overlay.confirmationRequests.isEmpty)
        await coordinator.stop()
    }

    /// The screen goes out of reach only after the change already landed: the person hears that it is done,
    /// not that the screen could not be reached, and no settings page is opened behind a screen nobody can see.
    @Test(arguments: ScreenOutOfReach.allCases)
    func wifiChangedBeforeTheScreenGoesOutOfReachIsReportedDone(_ reason: ScreenOutOfReach) async {
        let calls = Calls(), executor = FakeStepExecutor(), voice = FakeVoiceIO(), overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(settings: [.wifi]), agent: .withoutProcessID, isOfOnePress: true, log: { _ in }),
            controls: SystemControls(
                isWiFiOn: { true },
                setWiFi: { value in executor.unreachable.value = reason; return await calls.wifi(value) },
                showWiFiSettings: { await calls.showSettings() }),
            gate: SafetyStepGate.forTests(), executor: executor, observer: FakeObserver(),
            voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("desliga o Wi-Fi"))
        #expect(await calls.wifi == [false])
        #expect(await calls.shownSettings == 0)
        #expect(await voice.spokenTexts.contains(reason.message()) == false)
        #expect(await overlay.states.compactMap(\.1).contains(reason.message()) == false)
        await coordinator.stop()
    }

    /// The opposite: the change failed and the screen went out of reach with it. The turn still stops there,
    /// and the system's own page is not opened behind a screen nobody can see.
    @Test(arguments: ScreenOutOfReach.allCases)
    func wifiFailedWhileTheScreenGoesOutOfReachStillStops(_ reason: ScreenOutOfReach) async {
        let calls = Calls(), executor = FakeStepExecutor(), voice = FakeVoiceIO(), overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(settings: [.wifi]), agent: .withoutProcessID, isOfOnePress: true, log: { _ in }),
            controls: SystemControls(
                isWiFiOn: { true },
                setWiFi: { value in executor.unreachable.value = reason; _ = await calls.wifi(value); return .failed },
                showWiFiSettings: { await calls.showSettings() }),
            gate: SafetyStepGate.forTests(), executor: executor, observer: FakeObserver(),
            voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("desliga o Wi-Fi"))
        #expect(await calls.wifi == [false])
        #expect(await calls.shownSettings == 0)
        #expect(await overlay.states.compactMap(\.1).contains(reason.message()))
        #expect(await voice.spokenTexts.contains(reason.message()) == (reason != .locked))
        await coordinator.stop()
    }

    /// Every other way a request changes the computer goes through a step, and the same guard stops it before
    /// any confirmation is shown: opening, pressing, typing, a window, media and undo are ordinary steps here.
    @Test(arguments: ScreenOutOfReach.allCases)
    func aStepOfAnyKindChangesNothingBehindTheScreen(_ reason: ScreenOutOfReach) async throws {
        let actions: [Action] = [
            .openApplication(name: "Mail"),
            .openURL(URL(string: "https://example.invalid/")!),
            Action(line: "press tab")!,
            .click(target: .point(Point(x: 10, y: 10)), button: .left, count: 1),
            .typeText(text: "texto inventado", into: .focused),
            .performElementAction(ElementID(rawValue: "e1"), name: "AXPress"),
        ]
        for action in actions {
            let executor = FakeStepExecutor(), voice = FakeVoiceIO(), overlay = LoopFakeOverlay()
            executor.unreachable.value = reason
            let step = LoopTestFixtures.step(action, origin: .fastPath)
            let coordinator = SessionCoordinator(dependencies: .init(
                router: FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) },
                gate: FakeStepGate { _, _ in .allow }, executor: executor, observer: FakeObserver(),
                voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
            await coordinator.runTurn(transcript: LoopTestFixtures.transcript("faz isso"))
            #expect(await executor.executedSteps.isEmpty, "\(action)")
            #expect(await overlay.confirmationRequests.isEmpty, "\(action)")
            #expect(await overlay.states.compactMap(\.1).contains(reason.message()), "\(action)")
            await coordinator.stop()
        }
    }

    /// What only speaks — the time, a sum told back — changes nothing on the computer and keeps working.
    @Test(arguments: ScreenOutOfReach.allCases)
    func anAnswerThatChangesNothingStillAnswers(_ reason: ScreenOutOfReach) async {
        let executor = FakeStepExecutor(), voice = FakeVoiceIO(), overlay = LoopFakeOverlay()
        executor.unreachable.value = reason
        let coordinator = SessionCoordinator(dependencies: .init(
            router: FakeTurnRouter { _, _ in .local(steps: [], spokenReply: "São três horas.") },
            gate: FakeStepGate { _, _ in .allow }, executor: executor, observer: FakeObserver(),
            voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("que horas são"))
        #expect(await executor.executedSteps.isEmpty)
        #expect(await voice.spokenTexts.contains("São três horas."))
        await coordinator.stop()
    }
}
