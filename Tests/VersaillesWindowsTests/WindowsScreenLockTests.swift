import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

@MainActor private final class Answers {
    var now: (Int32, Int32) = (0, 0)
}

@Suite("What the two Windows sources say about the lock", .timeLimit(.minutes(2)))
struct WindowsScreenLockTests {
    @Test(arguments: [
        (-1, -1, .unknown), (-1, 0, .unlocked), (-1, 1, .locked),
        (0, -1, .unlocked), (0, 0, .unlocked), (0, 1, .locked),
        (1, -1, .locked), (1, 0, .locked), (1, 1, .locked),
    ] as [(Int32, Int32, ScreenLockAnswer)])
    func nineCombinations(session: Int32, desktop: Int32, expected: ScreenLockAnswer) {
        #expect(WindowsScreenLock.decide(session: { session }, desktop: { desktop }).decision == expected)
    }

    /// The element does not exist: what answers is the screen, asked before anything is tried on it.
    @Test func nothingIsChangedByAccessibilityOnACoveredScreen() async {
        let reader = WindowsAccessibilityReader(checkReach: { throw ScreenOutOfReach.locked })
        let field = ElementID(rawValue: "1.2.3")
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.perform("AXPress", on: field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.setValue("azul", on: field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.select(field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.focus(field) }
    }

    /// Other tests count in the same process, so only the growth is asked about.
    @Test func eachSourceThatCannotAnswerIsCounted() {
        let before = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        let after = WindowsScreenLock.decide(session: { -1 }, desktop: { -1 })
        #expect(after.sessionFailures > before.sessionFailures && after.desktopFailures > before.desktopFailures)
    }

    @Test func bothSourcesRefusingStopsAndSaysWhy() {
        let lock = WindowsScreenLock.decide(session: { -1 }, desktop: { -1 })
        #expect(ScreenOutOfReach.now(lock: lock, front: (nil, nil), desktop: "", pause: {}) == .unknownScreen)
    }

    /// Not knowing is not a free screen.
    @Test func aSourceWithNoAnswerStops() {
        let free = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        let noSession = WindowsScreenLock.decide(session: { -1 }, desktop: { 0 })
        func now(_ lock: WindowsScreenLock.Report, program: String? = "exemplo", desktop: String? = "Default") -> ScreenOutOfReach? {
            .now(lock: lock, front: (program, nil), desktop: desktop, isOnTheConsole: true, pause: {})
        }
        #expect(now(free) == nil)
        #expect(now(noSession, program: nil) == .unknownScreen)
        #expect(now(noSession, desktop: "") == .unknownScreen)
        #expect(now(free, program: nil) == .unknownScreen)
        #expect(now(free, desktop: "") == .unknownScreen)
        // What one source says for certain goes before what another could not.
        #expect(now(noSession, desktop: nil) == .systemWindow)
    }

    /// With the Remote Desktop service off the session never answers, and the app has to work all the same: each request
    /// goes on at once, with the failure counted.
    @Test func aSessionThatNeverAnswersStopsNothingOnTheScreenOfTheComputer() {
        var failures = 0, pauses = 0
        for _ in 0..<3 {
            let lock = WindowsScreenLock.decide(session: { -1 }, desktop: { 0 })
            #expect(ScreenOutOfReach.now(lock: lock, front: ("exemplo", "Edit"), desktop: "Default", isOnTheConsole: true,
                                         pause: { pauses += 1 }) == nil)
            #expect(lock.sessionFailures > failures)
            failures = lock.sessionFailures
        }
        #expect(pauses == 0)
        let missing = WindowsScreenLock.decide(session: { -1 }, desktop: { 0 })
        for program in ["LockApp", "LogonUI", "consent"] {
            #expect(ScreenOutOfReach.now(lock: missing, front: (program, nil), desktop: "Default", isOnTheConsole: true, pause: {}) == .systemWindow)
        }
        #expect(ScreenOutOfReach.now(lock: missing, front: nil, desktop: "Default", isOnTheConsole: true, pause: {}) == .unknownScreen)
    }

    /// Of a session that was left (another user in front, a remote one closed) Windows opens the desktop that comes back with
    /// it, "Default", and its programs are as they were. Nobody sees it.
    @Test func aSessionThatWasLeftAndDoesNotAnswerStops() {
        let missing = WindowsScreenLock.decide(session: { -1 }, desktop: { 0 })
        #expect(ScreenOutOfReach.now(lock: missing, front: ("exemplo", "Edit"), desktop: "Default", isOnTheConsole: false, pause: {}) == .unknownScreen)
        // A remote session in use says that it is unlocked, and is not the one of the computer's own screen.
        let free = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        #expect(ScreenOutOfReach.now(lock: free, front: ("exemplo", "Edit"), desktop: "Default", isOnTheConsole: false, pause: {}) == nil)
    }

    @Test func onlyAnUnlockedDefaultDesktopCanBeEmpty() {
        let free = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        let locked = WindowsScreenLock.decide(session: { 1 }, desktop: { 0 })
        let missing = WindowsScreenLock.decide(session: { -1 }, desktop: { 0 })
        #expect(ScreenOutOfReach.now(lock: locked, front: nil, desktop: "Default", pause: {}) == .locked)
        #expect(ScreenOutOfReach.now(lock: missing, front: nil, desktop: "Default", pause: {}) == .unknownScreen)
        #expect(ScreenOutOfReach.now(lock: free, front: nil, desktop: nil, pause: {}) == .systemWindow)
        for name in ["", "Other"] {
            #expect(ScreenOutOfReach.now(lock: free, front: nil, desktop: name, pause: {}) == .unknownScreen)
        }
        #expect(ScreenOutOfReach.now(lock: free, front: (nil, "Edit"), desktop: "Default", pause: {}) == .unknownScreen)
        #expect(ScreenOutOfReach.now(lock: free, front: ("consent", nil), desktop: "Default", pause: {}) == .systemWindow)
    }

    /// One read with no process name stops no request: the second one decides.
    @Test func allIsAskedOnceMoreBeforeSayingItIsNotKnown() {
        let free = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        var programs: [String?] = [nil, "exemplo"], pauses = 0
        func next() -> String? { programs.removeFirst() }
        #expect(ScreenOutOfReach.now(lock: free, front: (next(), nil), desktop: "Default",
                                     pause: { pauses += 1 }) == nil)
        #expect(pauses == 1 && programs.isEmpty)
        programs = [nil, nil]
        #expect(ScreenOutOfReach.now(lock: free, front: (next(), nil), desktop: "Default",
                                     pause: { pauses += 1 }) == .unknownScreen)
        #expect(pauses == 2 && programs.isEmpty)
        // A clear answer is not asked for again.
        #expect(ScreenOutOfReach.now(lock: free, front: ("consent", nil), desktop: "Default",
                                     pause: { pauses += 1 }) == .systemWindow)
        #expect(pauses == 2)
    }

    /// The process of the system cannot be opened; the list of processes still names it.
    @Test func aProgramThatCannotBeOpenedIsStillNamed() {
        let own = Int32(bitPattern: GetCurrentProcessId())
        #expect(listedProcessName(pid: own)?.lowercased() == processExecutableName(pid: own)?.lowercased())
        #expect(listedProcessName(pid: 4) == "System")
    }

    /// The permission window has a desktop of its own, which this process may not open.
    @Test func thePermissionWindowIsAskingForPermissionNotALockedScreen() {
        let lock = WindowsScreenLock.decide(session: { 0 }, desktop: { -1 })
        let reason = ScreenOutOfReach.now(lock: lock, front: (nil, nil), desktop: nil)
        #expect(reason == .systemWindow)
        #expect(reason?.message(preferredLanguages: ["pt-BR"]).contains("pedindo a sua permissão") == true)
    }

    /// An absence goes only with the unlock, which never comes for a permission window, a desktop of its own that can be
    /// read (a screen saver, a program that asks for a password apart) or a source that failed once.
    @Test(arguments: [(0, -1), (-1, -1), (0, 1), (-1, 1)] as [(Int32, Int32)])
    @MainActor func aQuestionOfWindowsLeavesThePersonPresent(session: Int32, desktop: Int32) {
        let windows = Answers()
        let presence = SessionPresence(observe: { _ in {} }, read: {
            .windows(session: windows.now.0, desktop: windows.now.1, onScreen: true)
        })
        presence.start { _ in }
        windows.now = (session, desktop)
        #expect(presence.confirmPresent())
        windows.now = (0, 0)
        #expect(presence.confirmPresent(), "the next request works")
        windows.now = (1, -1)
        #expect(!presence.confirmPresent())
        presence.stop()
    }

    @Test(arguments: ["consent", "CredentialUIBroker", "LogonUI", "LockApp"])
    func eachPasswordOrConsentProgramKeepsTheScreenOutOfReach(program: String) {
        let lock = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        #expect(ScreenOutOfReach.now(lock: lock, front: (program, nil), desktop: "Default") == .systemWindow)
    }

    /// Asked with the window of a test, the answer is this program: Windows gives a thread and a process for a window.
    @Test(.graphical) func theProgramOfAWindowIsItsProcess() throws {
        let window = try #require(wideString("STATIC").withUnsafeBufferPointer { name in
            CreateWindowExW(0, name.baseAddress, nil, DWORD(WS_POPUP), 0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { _ = DestroyWindow(window) }
        let mine = try #require(processExecutableName(pid: Int32(bitPattern: GetCurrentProcessId())))
        #expect(ScreenOutOfReach.program(of: window) == mine)
    }
}
