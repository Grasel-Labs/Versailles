import CoreAudio
import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Apple's speech model: on this Mac, reserved, missing")
struct AppleSpeechInventoryTests {
    /// The system as measured: a language nobody reserved reads as missing, though its model is there.
    private final class System: @unchecked Sendable {
        let log = Locked<[String]>([]), reserved: Locked<[String]>
        let installed: [String], limit: Int, isBroken: Bool
        // Its own queue and a clock that stands still: the shared queue and the Mac's real clock let another test or a
        // busy machine make a question here give up at the production deadline.
        let slot = TimeoutCallSlot(), clock = HandClock()
        init(installed: [String], reserved: [String] = [], limit: Int = 5, isBroken: Bool = false) {
            self.installed = installed
            self.reserved = Locked(reserved)
            self.limit = limit
            self.isBroken = isBroken
        }
        var inventory: AppleSpeechInventory {
            AppleSpeechInventory(
                slot: slot, clock: clock,
                isSupported: { $0 != "xx_XX" },
                status: { [self] in installed.contains($0) && reserved.value.contains($0) ? .installed : .needsDownload },
                installed: { [self] in installed }, reserved: { [self] in reserved.value },
                reserve: { [self] identifier in
                    log.update { $0.append("reserve \(identifier)") }
                    guard !isBroken, reserved.value.count < limit else { throw CocoaError(.featureUnsupported) }
                    reserved.update { $0.append(identifier) }
                },
                release: { [self] identifier in
                    log.update { $0.append("release \(identifier)") }
                    reserved.update { $0.removeAll { $0 == identifier } }
                })
        }
    }

    @Test func aModelOnThisMacIsReservedAndReady() async {
        let system = System(installed: ["pt_BR", "en_US"])
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .ready)
        #expect(system.log.value.isEmpty, "a report only reads")
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(system.log.value == ["reserve pt_BR"])
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .reserved)
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(system.log.value.count == 1, "once is enough")
    }

    @Test func aMissingModelIsNotReserved() async {
        let system = System(installed: ["en_US"])
        #expect(await system.inventory.state(ofBCP47: "pt-BR") == .needsDownload)
        #expect(await system.inventory.state(ofBCP47: "xx-XX") == .unsupported)
        #expect(await system.inventory.reported(ofBCP47: "pt-BR") == .missing)
        #expect(system.log.value.isEmpty)
    }

    @Test func withNoRoomTheOthersGoAndWithoutAReservationItStillListens() async {
        let full = System(installed: ["pt_BR"], reserved: ["en_US", "fr_FR"], limit: 2)
        #expect(await full.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(full.reserved.value == ["pt_BR"])
        let broken = System(installed: ["pt_BR"], isBroken: true)
        #expect(await broken.inventory.state(ofBCP47: "pt-BR") == .installed)
        #expect(broken.log.value == ["reserve pt_BR", "reserve pt_BR"], "tried twice, not forever")
    }
}

/// A question the system never answers is given up at the deadline: it
/// reads as "the system did not say" (`.unknown`), and while it is still
/// out no second question starts. Without the deadline this test never
/// finishes (the suite time limit ends it).
struct StuckInventoryTests {
    @Test func aQuestionThatNeverAnswersReadsAsUnknownOnce() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let calls = MacLockedState(0)
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])
        let inventory = AppleSpeechInventory(
            slot: slot, timeout: .seconds(2), clock: clock,
            isSupported: { _ in
                // The system that never answers: held until the test lets go.
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    release.withValue { $0.append(done) }
                }
                calls.withValue { $0 += 1 }
                return true
            },
            status: { _ in .installed },
            installed: { ["pt_BR"] },
            reserved: { [] },
            reserve: { _ in },
            release: { _ in })

        let first = Task { await inventory.state(ofBCP47: "pt-BR") }
        try await waitUntil("the question was asked") { !release.read { $0.isEmpty } && clock.sleepers == 1 }
        clock.move(by: .seconds(3))
        #expect(await first.value == .unknown, "past the deadline the system did not say")

        // The next question does not start a second call while the first is out.
        let second = Task { await inventory.reported(ofBCP47: "pt-BR") }
        #expect(await second.value == .unsupported)
        #expect(release.read { $0.count } == 1, "no new call while the stuck one is out")

        // When the system finally answers, the next question tries again.
        let stuck = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in stuck { done.resume() }
        try await waitUntil("the stuck question came back") { calls.read { $0 } == 1 }
        let third = Task { await inventory.state(ofBCP47: "pt-BR") }
        try await waitUntil("a fresh question started") { !release.read { $0.isEmpty } }
        let fresh = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in fresh { done.resume() }
        #expect(await third.value == .installed, "the next question asks again")
    }

    /// A model that is on this Mac reads as "to be downloaded" until reserved: only the list of what is installed
    /// tells them apart, so its silence is "the system did not say", never a model to download.
    @Test(.timeLimit(.minutes(1))) func silenceOnInstalledIsNotAModelToDownload() async throws {
        let clock = HandClock()
        let held = MacLockedState<[CheckedContinuation<Void, Never>]>([])
        func inventory() -> AppleSpeechInventory {
            AppleSpeechInventory(
                slot: TimeoutCallSlot(), timeout: .seconds(2), clock: clock,
                isSupported: { _ in true },
                status: { _ in .needsDownload },
                installed: {
                    await withCheckedContinuation { done in held.withValue { $0.append(done) } }
                    return ["pt_BR"]
                },
                reserved: { [] }, reserve: { _ in }, release: { _ in })
        }
        func silent<T: Sendable>(_ question: @escaping @Sendable () async -> T, asked: Int) async throws -> T {
            let answered = MacLockedState(false)
            let answer = Task {
                let said = await question()
                answered.withValue { $0 = true }
                return said
            }
            try await waitUntil("installed was asked") { held.read { $0.count } == asked }
            // The timers of the questions answered at once may still be on the clock, so their number says nothing
            // of this one. Only the deadline of `installed` can bring the answer now: the clock goes on until it does.
            try await waitUntil("installed was given up", { answered.read { $0 } }, trying: { clock.move(by: .seconds(3)) })
            return await answer.value
        }
        let first = inventory(), second = inventory()
        #expect(try await silent({ await first.state(ofBCP47: "pt-BR") }, asked: 1) == .unknown)
        #expect(try await silent({ await second.reported(ofBCP47: "pt-BR") }, asked: 2) == .unsupported)
        for done in held.read({ $0 }) { done.resume() }
    }

    /// "No" is not silence: a language the system does not offer reads as
    /// `.unsupported`, exactly as before the deadline existed, so callers
    /// never try it as if usable. Only the unanswered question is
    /// `.unknown` (see `aQuestionThatNeverAnswersReadsAsUnknownOnce`).
    @Test func anUnsupportedLanguageReadsAsUnsupportedNotUnknown() async {
        let clock = HandClock()
        let inventory = AppleSpeechInventory(
            slot: TimeoutCallSlot(), timeout: .seconds(2), clock: clock,
            isSupported: { _ in false },
            status: { _ in .installed },
            installed: { [] },
            reserved: { [] },
            reserve: { _ in },
            release: { _ in })
        #expect(await inventory.state(ofBCP47: "xx-YY") == .unsupported, "the system's no is still a no")
    }

    /// Cancellation is the person closing the panel mid-question, not a
    /// silent system: it must not mark the slot, or the next listening
    /// would find the Apple voice gone (`FinalizeTimeout`) while the
    /// cancelled question is still out.
    @Test func aCancelledQuestionDoesNotBlockTheNextOne() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])
        let inventory = AppleSpeechInventory(
            slot: slot, timeout: .seconds(30), clock: clock,
            isSupported: { _ in
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    release.withValue { $0.append(done) }
                }
                return true
            },
            status: { _ in .installed },
            installed: { ["pt_BR"] },
            reserved: { [] },
            reserve: { _ in },
            release: { _ in })

        let first = Task { await inventory.state(ofBCP47: "pt-BR") }
        try await waitUntil("the question was asked") { !release.read { $0.isEmpty } }
        first.cancel()
        _ = await first.value

        // The next question starts at once, even though the cancelled one
        // has not answered yet.
        let second = Task { await inventory.reported(ofBCP47: "pt-BR") }
        try await waitUntil("the next question was asked") { release.read { $0.count } == 2 }

        let held = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in held { done.resume() }
        #expect(await second.value == .ready, "the question after a cancellation asks again")
    }
}

/// The session opening's three system questions share one deadline counted
/// from entry, through the slot: steps that each answer within the budget
/// but together pass it are still given up at the budget, and while an
/// abandoned question is out no new opening starts another on top of it.
struct StuckSessionOpeningTests {
    @Test @available(macOS 26, *) func twoStepsTogetherPastTheDeadlineAreGivenUpOnce() async throws {
        let clock = HandClock()
        let slot = TimeoutCallSlot()
        let deadline = Deadline(clock: clock, budget: .seconds(2))
        let release = MacLockedState<[CheckedContinuation<Void, Never>]>([])

        // First question answers after 1.5 s of the 2 s budget.
        let first = Task { try await AppleSpeechSession.opening(slot: slot, deadline: deadline) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                release.withValue { $0.append(done) }
            }
            return 1
        } }
        try await waitUntil("the first question was asked") { !release.read { $0.isEmpty } && clock.sleepers == 1 }
        clock.move(by: .milliseconds(1500))
        let heldFirst = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in heldFirst { done.resume() }
        #expect((try? await first.value) == 1)
        try await waitUntil("the first timer is gone") { clock.sleepers == 0 }

        // Second question never answers. The budget has 0.5 s left, not a
        // fresh 2 s: 1 s more gives the opening up.
        let second = Task { try await AppleSpeechSession.opening(slot: slot, deadline: deadline) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                release.withValue { $0.append(done) }
            }
            return 2
        } }
        try await waitUntil("the second question was asked") { !release.read { $0.isEmpty } && clock.sleepers == 1 }
        clock.move(by: .seconds(1))
        do {
            _ = try await second.value
            Issue.record("past the opening deadline the question should have been given up")
        } catch is FinalizeTimeout {
            // Given up at the one deadline, as written.
        }

        // A new opening while that question is still out starts no second
        // call on top of it.
        let third = Task { try await AppleSpeechSession.opening(slot: slot, deadline: deadline) { 3 } }
        do {
            _ = try await third.value
            Issue.record("a new opening should not start while the stuck question is out")
        } catch is FinalizeTimeout {
            // The slot is still holding the abandoned question.
        }
        #expect(release.read { $0.count } == 1, "no new call while the stuck one is out")

        let held = release.read({ $0 })
        release.withValue { $0 = [] }
        for done in held { done.resume() }
    }
}
