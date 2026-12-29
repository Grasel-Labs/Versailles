import CoreGraphics
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// The windows are listed again whenever something that must stay out of the picture may be in it.
struct KeptCaptureFilterTests {
    private static let request = CaptureFilterRequest(excludeOwnWindows: true)
    private static let own: pid_t = 10, passwords: pid_t = 20

    /// A screen whose windows the test moves, and how many times they were listed and pictures taken.
    private final class Desk: @unchecked Sendable {
        let state = MacLockedState((
            now: CaptureSurroundings(displays: ["1 main"], leftOut: [:]) as CaptureSurroundings?,
            looks: 0, listed: 0, windows: Set<CGWindowID>(), processes: Set<pid_t>()))

        /// `afterListing` is told which filter was just made, before anyone uses it.
        func filters(afterListing: @escaping @Sendable (Int) -> Void = { _ in }) -> KeptCaptureFilter<Int> {
            KeptCaptureFilter(surroundings: { _ in
                self.state.withValue { state in
                    state.looks += 1
                    return state.now
                }
            }, make: { _ in
                let made = self.state.withValue { state in
                    state.listed += 1
                    return KeptCaptureFilter<Int>.Made(filter: state.listed, windows: state.windows, processes: state.processes)
                }
                afterListing(made.filter)
                return made
            }, clock: HandClock())  // no deadline here: a loaded machine must not be read as a silent system
        }

        var looks: Int { state.read { $0.looks } }
        var listed: Int { state.read { $0.listed } }

        /// A window of `process` on screen, which a list made from now on knows.
        func show(_ window: CGWindowID, of process: pid_t) {
            state.withValue { state in
                state.now?.leftOut[window] = process
                state.windows.insert(window)
                state.processes.insert(process)
            }
        }
    }

    @Test func theSameScreenIsListedOnce() async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        for _ in 0..<3 { #expect(try await filters.capture(Self.request) { $0 } == 1) }
        #expect(desk.listed == 1)
    }

    /// Each look at the screen costs a list of its windows, while the person waits.
    @Test func aKeptFilterLooksOnceOnEachSideOfThePicture() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        let ready = desk.looks
        let before = try await filters.capture(Self.request) { _ in desk.looks - ready }
        #expect(before == 1)
        #expect(desk.looks - ready == 2)
    }

    @Test func aWindowThatOpensWhileTheFilterIsMadeIsSeenBeforeThePicture() async throws {
        let desk = Desk()
        let filters = desk.filters { if $0 == 1 { desk.show(3, of: Self.passwords) } }
        let used = MacLockedState<[Int]>([])
        _ = try await filters.capture(Self.request) { filter in used.withValue { $0.append(filter) } }
        #expect(used.read { $0 } == [2])
    }

    /// Versailles' pill, another of its windows, or a password manager opened after the list was made.
    @Test(arguments: [(2, own), (3, passwords)] as [(CGWindowID, pid_t)])
    func aWindowThatMustStayOutAndIsNotKnownIsListedBeforeThePicture(window: CGWindowID, process: pid_t) async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        desk.show(window, of: process)
        #expect(try await filters.capture(Self.request) { $0 } == 2)
    }

    @Test func aPictureDuringWhichOneOpensIsThrownAway() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        let used = MacLockedState<[Int]>([])
        let picture = try await filters.capture(Self.request) { filter in
            used.withValue { $0.append(filter) }
            if filter == 1 { desk.show(3, of: Self.passwords) }
            return filter
        }
        #expect(picture == 2 && used.read { $0 } == [1, 2])
    }

    @Test func aPictureIsCheckedAgainstTheFilterThatTookIt() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        let picture = try await filters.capture(Self.request) { filter in
            if filter == 1 {
                desk.show(3, of: Self.passwords)
                await filters.renewIfNeeded(for: Self.request)
            }
            return filter
        }
        #expect(picture > 1)
    }

    /// The first picture is lost to a display that changed, and the password manager opens during the second.
    @Test func thePictureTakenAgainIsLookedAtToo() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                if filter == 1 { desk.state.withValue { $0.now?.displays = ["2 main"] } } else { desk.show(3, of: Self.passwords) }
                return filter
            }
        }
        // The next one knows it.
        #expect(try await filters.capture(Self.request) { $0 } == 3)
    }

    @Test func anotherWindowOfWhatIsLeftOutDoesNotCostThePictureTakenAgain() async throws {
        let desk = Desk()
        desk.show(1, of: Self.own)
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        let picture = try await filters.capture(Self.request) { filter in
            desk.show(filter == 1 ? 2 : 3, of: Self.own)
            return filter
        }
        #expect(picture == 2)
    }

    @Test func anotherDisplayOrAnotherRequestIsListedAgain() async throws {
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        desk.state.withValue { $0.now?.displays = ["1 main", "2"] }
        #expect(try await filters.capture(Self.request) { $0 } == 2)
        #expect(try await filters.capture(CaptureFilterRequest(excludeOwnWindows: false)) { $0 } == 3)
    }

    /// Before the first picture, or by the time any of them was taken.
    @Test func whenTheWindowsCannotBeSeenThereIsNoPicture() async throws {
        let desk = Desk()
        let filters = desk.filters()
        let seen = desk.state.read { $0.now }
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                desk.state.withValue { $0.now = nil }
                return filter
            }
        }
        let used = MacLockedState(0)
        await #expect(throws: VersaillesError.self) {
            try await filters.capture(Self.request) { filter in
                used.withValue { $0 += 1 }
                return filter
            }
        }
        #expect(used.read { $0 } == 0)
        desk.state.withValue { $0.now = seen }
        _ = try await filters.capture(Self.request) { $0 }
    }

    @Test func aFilterThatFailsIsMadeAgainOnceAndItsErrorIsTold() async throws {
        struct Failure: Error {}
        let desk = Desk()
        let filters = desk.filters()
        _ = try await filters.capture(Self.request) { $0 }
        #expect(try await filters.capture(Self.request) { if $0 == 1 { throw Failure() } else { $0 } } == 2)
        await #expect(throws: Failure.self) { try await filters.capture(Self.request) { _ in throw Failure() } as Int }
    }

    @Test func gettingReadyListsOnlyWhenNeeded() async throws {
        let desk = Desk()
        let filters = desk.filters()
        await filters.renewIfNeeded(for: Self.request)
        await filters.renewIfNeeded(for: Self.request)
        #expect(desk.listed == 1)
        desk.show(2, of: Self.own)
        await filters.renewIfNeeded(for: Self.request)
        #expect(try await filters.capture(Self.request) { $0 } == 2)
    }

    @Test(.enabled(if: DesktopSession.isPresent, "With no desktop session there is no window server to describe."))
    func thisScreenCanBeDescribedWithoutAPermission() throws {
        let now = try #require(CaptureSurroundings.now(Self.request))
        #expect(!now.displays.isEmpty)
    }
}

/// A make that never answers is given up at the deadline: no picture, and no
/// second listing is started while the first is still out. Without the
/// deadline this test never finishes (the suite time limit ends it).
struct StuckListingTests {
    @Test func aListingThatNeverAnswersIsGivenUpOnce() async throws {
        let clock = HandClock()
        let calls = MacLockedState(0)
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])
        let filters = KeptCaptureFilter<Int>(
            surroundings: { _ in CaptureSurroundings(displays: ["1 main"], leftOut: [:]) },
            make: { _ in
                // The system that never answers: held until the test lets go.
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    release.withValue { $0.append(done) }
                }
                calls.withValue { $0 += 1 }
                return KeptCaptureFilter<Int>.Made(filter: calls.read { $0 }, windows: [], processes: [])
            },
            timeout: .seconds(2), clock: clock)
        let request = CaptureFilterRequest(excludeOwnWindows: true)

        let first = Task { try? await filters.capture(request) { $0 } }
        try await waitUntil("the listing was started") {
            calls.read { $0 } == 0 && !release.read { $0.isEmpty } && clock.sleepers == 1
        }
        clock.move(by: .seconds(3))
        #expect(await first.value == nil, "past the deadline there is no picture")
        #expect(calls.read { $0 } == 0, "the listing never answered")

        // The next picture does not start a second listing while the first is out.
        let second = Task { try? await filters.capture(request) { $0 } }
        #expect(await second.value == nil)
        #expect(release.read { $0.count } == 1, "no new call while the stuck one is out")

        // When the system finally answers, its late filter is thrown away.
        let late = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in late { done.resume() }
        try await waitUntil("the stuck make came back") { calls.read { $0 } == 1 }
        let third = Task { try? await filters.capture(request) { $0 } }
        try await waitUntil("a fresh listing started") { !release.read { $0.isEmpty } }
        let fresh = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in fresh { done.resume() }
        #expect(await third.value == 2, "the next picture tries again with a fresh filter, not the late one")
    }
}

/// Cancellation is the person moving on, not a silent system: a call
/// cancelled mid-flight must not mark the slot, or the next picture would
/// fail at once with no picture while the cancelled call is still out.
struct CancelledCallDoesNotBlockNextTests {
    @Test func aCancelledCallDoesNotBlockTheNextOne() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])

        let first = Task { try await slot.run(timeout: .seconds(30), clock: clock) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                release.withValue { $0.append(done) }
            }
            return 1
        } }
        try await waitUntil("the first call was started") { !release.read { $0.isEmpty } }
        first.cancel()
        do {
            _ = try await first.value
            Issue.record("the cancelled call should have thrown CancellationError")
        } catch is CancellationError {
            // The person moved on; nothing is marked.
        }

        // The next call starts at once, even though the cancelled one has
        // not answered yet.
        let second = try await slot.run(timeout: .seconds(30), clock: clock) { 2 }
        #expect(second == 2, "the call after a cancellation runs")

        // Let the cancelled call finish so nothing leaks past the test.
        let held = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in held { done.resume() }
    }
}

/// One deadline for the whole picture, counted from entry: each step waits
/// only for the time that is left. Two listings that each answer within
/// the budget but together pass it are still given up at the budget —
/// with a fresh timeout per step this would wait twice as long.
struct OneDeadlineForTheWholePictureTests {
    @Test func twoStepsTogetherPastTheDeadlineAreGivenUp() async throws {
        let clock = HandClock()
        let now = MacLockedState<CaptureSurroundings?>(CaptureSurroundings(displays: ["1 main"], leftOut: [:]))
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])
        let filters = KeptCaptureFilter<Int>(
            surroundings: { _ in now.read { $0 } },
            make: { _ in
                // Held until the test lets go: a listing that takes its time.
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    release.withValue { $0.append(done) }
                }
                return KeptCaptureFilter<Int>.Made(filter: 1, windows: [], processes: [])
            },
            timeout: .seconds(2), clock: clock)
        let request = CaptureFilterRequest(excludeOwnWindows: true)

        let picture = Task { try? await filters.capture(request) { filter -> Int in
            // A window that must stay out came in while the picture was taken.
            now.withValue { $0?.leftOut[99] = 20 }
            return filter
        } }
        // First listing answers after 1.5 s of the 2 s budget.
        try await waitUntil("the first listing was started") { !release.read { $0.isEmpty } && clock.sleepers == 1 }
        clock.move(by: .milliseconds(1500))
        let first = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in first { done.resume() }
        // The picture forces a second listing, which never answers. The
        // budget has 0.5 s left, not a fresh 2 s: 1 s more gives it up.
        try await waitUntil("the second listing was started") { !release.read { $0.isEmpty } && clock.sleepers == 1 }
        clock.move(by: .seconds(1))
        #expect(await picture.value == nil, "past the one deadline there is no picture")

        // A fresh picture while that listing is still out starts no second
        // listing on top of it.
        let next = Task { try? await filters.capture(request) { $0 } }
        #expect(await next.value == nil)
        #expect(release.read { $0.count } == 1, "no new call while the stuck one is out")

        let held = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in held { done.resume() }
    }
}

/// Calls the system never answers: held until the test lets them go.
private final class Silent: Sendable {
    private let held = MacLockedState<[CheckedContinuation<Void, Never>]>([])
    var calls: Int { held.read { $0.count } }

    func answer() async {
        await withCheckedContinuation { done in held.withValue { $0.append(done) } }
    }

    func letGoOfTheFirst() { held.withValue { $0.removeFirst() }.resume() }

    func letGo() {
        let all = held.read { $0 }
        held.withValue { $0 = [] }
        for done in all { done.resume() }
    }
}

struct LostCallSlotTests {
    private static func ask(
        _ slot: TimeoutCallSlot, _ clock: HandClock, _ system: Silent
    ) -> Task<Void, any Error> {
        Task { try await slot.run(timeout: .seconds(5), clock: clock) { await system.answer() } }
    }

    /// One call more thirty seconds after a deadline, never more than two out.
    @Test(.timeLimit(.minutes(1))) func aCallThatNeverReturnsDoesNotCloseTheSlotForGood() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let system = Silent()
        func refused() async {
            await #expect(throws: FinalizeTimeout.self) { try await Self.ask(slot, clock, system).value }
        }
        func giveUp(_ call: Task<Void, any Error>, asked: Int) async throws {
            try await waitUntil("asked and timer armed") { system.calls == asked && clock.sleepers == 1 }
            clock.move(by: .seconds(6))
            await #expect(throws: FinalizeTimeout.self) { try await call.value }
        }

        try await giveUp(Self.ask(slot, clock, system), asked: 1)
        clock.move(by: .seconds(29))
        await refused()
        clock.move(by: .seconds(1))
        let second = Self.ask(slot, clock, system)
        try await waitUntil("the one new call was asked") { system.calls == 2 }
        await refused()  // one at a time while the first is out
        try await giveUp(second, asked: 2)
        clock.move(by: .seconds(3600))
        await refused()
        #expect(system.calls == 2, "never more than two out")

        system.letGoOfTheFirst()
        // The slot hears of it a moment later.
        var third: Task<Void, any Error>?
        try await waitUntil("a place is free again", { system.calls == 2 }, trying: {
            guard system.calls == 1 else { return }
            let call = Self.ask(slot, clock, system)
            try await Task.sleep(for: .milliseconds(20))
            if system.calls == 2 { third = call }
        })
        system.letGo()
        try await third?.value
    }

    /// Stopping counts too: no wait for the next one, and still two at most.
    @Test(.timeLimit(.minutes(1))) func cancelledCallsDoNotPileUp() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let system = Silent()
        for round in 1...5 {
            let call = Self.ask(slot, clock, system)
            try await waitUntil("asked, or refused") { system.calls >= min(round, 2) }
            try await Task.sleep(for: .milliseconds(20))
            call.cancel()
            _ = await call.result
        }
        #expect(system.calls == 2)
        system.letGo()
    }
}
