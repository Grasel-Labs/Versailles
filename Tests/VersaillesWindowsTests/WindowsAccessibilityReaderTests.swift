import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// Closed until it is opened, and open from then on.
private final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    @discardableResult func wait(seconds: Double = .infinity) -> Bool {
        guard semaphore.wait(timeout: seconds.isFinite ? .now() + seconds : .distantFuture) == .success else { return false }
        semaphore.signal()
        return true
    }
}

/// A window that, like a browser's, has its page only after it was asked for a while. Out of the screen.
private final class SlowPage: @unchecked Sendable {
    /// One look at an empty window takes three.
    nonisolated(unsafe) private static var questionsToGo = 0
    /// What was asked is remembered by program, and they are all of this one: one at a time, each from nothing.
    private static let turn = DispatchSemaphore(value: 1)
    private(set) var window: HWND?

    init(questions: Int = 45, patience: UInt32 = 0) {
        Self.turn.wait()
        Self.questionsToGo = questions
        versailles_uia_forget_pages(patience)
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            LoadLibraryW(wideString("Msftedit.dll"))
            wideString("Chrome_WidgetWin_test").withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.lpfnWndProc = { window, message, wide, long in
                    if message == UINT(WM_GETOBJECT) {
                        SlowPage.questionsToGo -= 1
                        if SlowPage.questionsToGo == 0 { PostMessageW(window, UINT(WM_APP), 0, 0) }
                    } else if message == UINT(WM_APP + 1) {
                        // Another window of the same program, whose page never comes. Far from any screen, whatever its size.
                        let kind = SlowPage.Another(rawValue: Int(wide)) ?? .resizable
                        let width = kind == .fullScreen ? GetSystemMetrics(SM_CXVIRTUALSCREEN) : 100
                        let height = kind == .fullScreen ? GetSystemMetrics(SM_CYVIRTUALSCREEN) : 100
                        let other = CreateWindowExW(DWORD(WS_EX_NOACTIVATE | (kind == .menu ? WS_EX_TOOLWINDOW : 0)),
                                                    wideString("Chrome_WidgetWin_test"), nil,
                                                    DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | (kind == .fullScreen ? 0 : DWORD(WS_THICKFRAME)),
                                                    -30_000, -30_000, width, height, nil, nil, GetModuleHandleW(nil), nil)
                        return LRESULT(Int(bitPattern: other))
                    } else if message == UINT(WM_APP + 2) {
                        // A notice, over the page when there is one: `wide` says whether the rest of it is still read.
                        let page = FindWindowExW(window, nil, wideString("RICHEDIT50W"), nil)
                        if page != nil, wide == 0 { DestroyWindow(FindWindowExW(page, nil, wideString("BUTTON"), nil)) }
                        let size = Int32(long)
                        // A window of its own over the page, as a browser's notice is: told apart from it, never inside it.
                        var at = RECT()
                        GetWindowRect(page ?? window, &at)
                        let notice = CreateWindowExW(0, wideString("#32770"), nil, DWORD(WS_POPUP) | DWORD(WS_VISIBLE),
                                                     at.left + (100 - size) / 2, at.top + (100 - size) / 2,
                                                     size, size, window, nil, GetModuleHandleW(nil), nil)
                        _ = CreateWindowExW(0, wideString("BUTTON"), nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 10, 10,
                                            notice, nil, GetModuleHandleW(nil), nil)
                    } else if message == UINT(WM_APP + 3) {
                        // A modal notice: a window of its own, over one that takes nothing meanwhile.
                        var at = RECT()
                        GetWindowRect(window, &at)
                        _ = CreateWindowExW(DWORD(WS_EX_NOACTIVATE), wideString("#32770"), nil,
                                            DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | DWORD(WS_CAPTION), at.left + 30, at.top + 30, 40, 40,
                                            window, nil, GetModuleHandleW(nil), nil)
                        EnableWindow(window, false)
                    } else if message == UINT(WM_APP) {
                        // Windows tells a rich text of many lines as a document. It starts below what a browser has above its page.
                        let page = CreateWindowExW(0, wideString("RICHEDIT50W"), nil, DWORD(WS_CHILD | WS_VISIBLE | ES_MULTILINE), 0, 10, 100, 90,
                                                   window, nil, GetModuleHandleW(nil), nil)
                        _ = CreateWindowExW(0, wideString("BUTTON"), nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 20, 20,
                                            page, nil, GetModuleHandleW(nil), nil)
                    } else if message == UINT(WM_DESTROY) {
                        PostQuitMessage(0)
                    }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW), name.baseAddress, nil, DWORD(WS_POPUP) | DWORD(WS_VISIBLE),
                                         -9000, -9000, 100, 100, nil, nil, GetModuleHandleW(nil), nil)
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
        }
        ready.wait()
    }

    func showItsPage() { SendMessageW(window, UINT(WM_APP), 0, 0) }

    /// What else a browser opens: a window of its own, one in full screen, which has no frame, and a menu, which has one.
    enum Another: Int { case resizable, fullScreen, menu }

    /// A notice `size` wide and tall in the middle of a window, over its page when it has one: a window of its own.
    func showNotice(in window: HWND?, keepingThePage: Bool = false, size: Int = 40) {
        SendMessageW(window, UINT(WM_APP + 2), WPARAM(keepingThePage ? 1 : 0), LPARAM(size))
    }

    func showModalNotice() { SendMessageW(window, UINT(WM_APP + 3), 0, 0) }

    /// It goes with this one, when this one is closed.
    func openAnotherWindow(_ kind: Another) -> HWND? { HWND(bitPattern: Int(SendMessageW(window, UINT(WM_APP + 1), WPARAM(kind.rawValue), 0))) }

    func close() {
        PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        versailles_uia_forget_pages(0)
        Self.turn.signal()
    }
}

/// Each picture looks for the page once more, and on a busy computer one look may get no answer: asked as the app asks,
/// until something of the window is in sight, and not for longer than a minute.
private func coverOnceRead(of window: HWND, isBrowser: Bool? = nil) -> [Rect]? {
    let clock = ContinuousClock(), end = clock.now + .seconds(60), whole = wholeWindowRect(window).map { [$0] }
    var cover = passwordRects(of: window, isBrowser: isBrowser)
    while cover == whole, clock.now < end {
        Sleep(50)
        cover = passwordRects(of: window, isBrowser: isBrowser)
    }
    return cover
}

@Suite("WindowsAccessibilityReader own-process detection")
struct WindowsAccessibilityOwnProcessTests {
    @Test("console-hosted reader includes the current pid among own processes")
    func consoleHosted() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: true)
        #expect(reader.ownProcessIDs.contains(ProcessInfo.processInfo.processIdentifier))
    }

    @Test("desktop reader treats only the current pid as its own UI")
    func desktopOnly() {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        #expect(reader.ownProcessIDs == [ProcessInfo.processInfo.processIdentifier])
    }
}

// One at a time: a test that waits for its turn with the slow page would hold one of the few threads of the tests.
@Suite("WindowsAccessibilityReader streams and pinning", .graphical, .serialized)
struct WindowsAccessibilityStreamTests {
    /// Its first reading found a window with no page, and its first picture showed the password fields.
    @Test func aBrowserIsWaitedForUntilItShowsItsPage() throws {
        // Nine questions, not forty-five: a shallow look takes three and still finds no page, and this one
        // reading waits for the page on its own. Forty-five asked the fake window for fifteen looks, and on a
        // busy computer the two-second wait ended before it could answer that many.
        let browser = SlowPage(questions: 9)
        defer { browser.close() }
        let window = try #require(browser.window)
        // A look at the window alone waits for nothing: it is made many times while a change is awaited.
        versailles_uia_free(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 2, 0, 0, 0, 0))
        #expect(FindWindowExW(window, nil, wideString("RICHEDIT50W"), nil) == nil)
        let text = try #require(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 50, 0, 8, 0, 1))
        defer { versailles_uia_free(text) }
        #expect(String(cString: text).contains("Document"))
    }

    /// It answered that there were no password fields, and the picture went out with one that showed what was typed.
    @Test func aPageThatIsStillToComeIsCoveredWithNoFurtherWait() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        #expect(passwordRects(of: window) == [whole])
        let clock = ContinuousClock(), start = clock.now
        #expect(passwordRects(of: window) == [whole], "it may still come")
        #expect(clock.now - start < .milliseconds(1_500), "the wait of two seconds is made once")
        browser.showItsPage()
        // One look may get no answer on a busy computer: looked for again, as each picture does, for a minute.
        var cover = passwordRects(of: window)
        for _ in 0..<200 where cover == [whole] { Sleep(50); cover = passwordRects(of: window) }
        #expect(cover == [], "it came, and has no password field")
    }

    /// A page that takes longer than any patience is still one that may show anything.
    @Test func aBrowserStaysCoveredUntilItsPageIsRead() throws {
        let browser = SlowPage(questions: .max, patience: 1)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        #expect(passwordRects(of: window, isBrowser: true) == [whole])
        Sleep(20)
        #expect(passwordRects(of: window, isBrowser: true) == [whole], "its page has still not come")
        browser.showItsPage()
        #expect(coverOnceRead(of: window, isBrowser: true) == [], "it was read, and there is nothing to cover")
        for kind in [SlowPage.Another.resizable, .fullScreen] {
            let other = try #require(browser.openAnotherWindow(kind)), all = try #require(wholeWindowRect(other))
            #expect(passwordRects(of: other, isBrowser: true) == [all], "the page of one window says nothing about another")
        }
        let menu = try #require(browser.openAnotherWindow(.menu))
        #expect(coverOnceRead(of: menu, isBrowser: true) == [], "a menu has no page to wait for")
    }

    /// What is not read of a page stays covered, and the notice that is read is left to be seen.
    @Test func whereOnlyANoticeIsReadTheRestOfTheWindowIsCovered() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        browser.showItsPage()
        // The notice removes the page's only child. Until the first read the whole window must stay covered.
        try #require(coverOnceRead(of: window, isBrowser: true) == [], "the page is read before the notice comes")
        browser.showNotice(in: window)
        let cover = try #require(coverOnceRead(of: window, isBrowser: true))
        #expect(!cover.contains { $0.contains(whole.center) }, "the notice is in sight, window \(whole), cover \(cover)")
        for corner in [Point(x: whole.minX + 1, y: whole.minY + 1), Point(x: whole.maxX - 1, y: whole.maxY - 1),
                       Point(x: whole.minX + 1, y: whole.center.y), Point(x: whole.center.x, y: whole.maxY - 1)] {
            #expect(cover.contains { $0.contains(corner) }, "the window around it is covered")
        }
    }

    /// Nothing beside a modal notice can be used, read or not.
    @Test func whereANoticeIsModalTheRestOfTheWindowIsCovered() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        browser.showItsPage()
        #expect(coverOnceRead(of: window, isBrowser: true) == [], "the page is read before the notice comes")
        browser.showModalNotice()
        let cover = try #require(coverOnceRead(of: window, isBrowser: true))
        #expect(!cover.contains { $0.contains(whole.center) }, "the notice is in sight")
        for corner in [Point(x: whole.minX + 1, y: whole.minY + 1), Point(x: whole.maxX - 1, y: whole.maxY - 1)] {
            #expect(cover.contains { $0.contains(corner) }, "the rest is covered, though it is still read")
        }
    }

    /// A notice of a site's cookies takes nothing of the page away.
    @Test func aNoticeBesideThePageCoversNothing() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window)
        browser.showItsPage()
        browser.showNotice(in: window, keepingThePage: true)
        #expect(coverOnceRead(of: window, isBrowser: true) == [])
    }

    @Test func aNoticeAsLargeAsThePageLeavesNothingInSight() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window), whole = try #require(wholeWindowRect(window))
        browser.showItsPage()
        #expect(coverOnceRead(of: window, isBrowser: true) == [], "the page is read before the notice comes")
        browser.showNotice(in: window, size: 100)
        #expect(passwordRects(of: window, isBrowser: true) == [whole])
    }

    @Test func aNoticeOfABrowserWithNoPageIsLeftInSight() throws {
        let browser = SlowPage(questions: .max)
        defer { browser.close() }
        let window = try #require(browser.window)
        browser.showItsPage()
        #expect(coverOnceRead(of: window, isBrowser: true) == [])
        let other = try #require(browser.openAnotherWindow(.resizable)), whole = try #require(wholeWindowRect(other))
        browser.showNotice(in: other)
        let cover = try #require(coverOnceRead(of: other, isBrowser: true))
        #expect(!cover.contains { $0.contains(whole.center) }, "the notice is in sight")
        #expect(cover.contains { $0.contains(Point(x: whole.minX + 1, y: whole.minY + 1)) }, "the rest is covered")
    }

    /// Some programs are made with a browser and never tell of a page: covered for ever, nothing could be done in them.
    @Test func aProgramThatNeverHasAPageIsNotCoveredForEver() throws {
        let program = SlowPage(questions: .max, patience: 1)
        defer { program.close() }
        #expect(passwordRects(of: try #require(program.window)) == [])
    }

    /// The rows of the lists of older programs have no identity of their own.
    @Test func whatHasNoIdentityIsKnownByItsPlace() {
        #expect(versailles_uia_is_descendant_of("42,1", "42,1/5") == 1)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/5/0") == 1)
        #expect(versailles_uia_is_descendant_of("42,1", "42,15/5") == 0)
        #expect(versailles_uia_is_descendant_of("42,1/5", "42,1/55") == 0)
    }

    @Test("changes(for:) on an own-process app finishes immediately", .timeLimit(.minutes(1)))
    func ownAppChangesFinish() async {
        let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false)
        let app = AppRef(bundleID: nil, name: "self", pid: ProcessInfo.processInfo.processIdentifier)
        var received = 0
        for await _ in reader.changes(for: app) {
            received += 1
        }
        #expect(received == 0)
    }

    /// A change on its way wakes the very task being cancelled, so each would wait for the other, and with them whoever reads
    /// the screen: the shortcut never listened again.
    @Test(.timeLimit(.minutes(1))) func whoStopsListeningDoesNotWaitForTheChangeOnItsWay() async throws {
        let window = try #require("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { DestroyWindow(window) }
        let app = AppRef(bundleID: nil, name: "teste", pid: ProcessInfo.processInfo.processIdentifier)
        let change = Gate(), stopped = Gate(), told = Gate()
        let changes = AsyncStream<AccessibilityChange> { continuation in
            let box = ChangeEventBox(continuation: continuation, isOwnWindow: { _ in
                told.open()
                change.wait()
                return false
            }, scopedApp: app)
            continuation.onTermination = { _ in box.terminate() }
            box.start(targetPid: app.pid)
        }
        let listening = Task { for await _ in changes {} }
        NotifyWinEvent(DWORD(EVENT_OBJECT_VALUECHANGE), window, -4 /* OBJID_CLIENT */, 0)
        #expect(told.wait(seconds: 10), "Windows tells the change")
        Thread.detachNewThread {
            listening.cancel()
            stopped.open()
        }
        #expect(stopped.wait(seconds: 5), "the change is still on its way")
        change.open()
        #expect(stopped.wait(seconds: 5), "and it arrived")
        await listening.value
    }

    @Test("pin on a vanished runtime id throws ApprovedElementError.vanished")
    func pinVanished() async {
        let reader = WindowsAccessibilityReader()
        let element = ScreenElement(
            id: ElementID(rawValue: "999999,888888,777777"),
            role: .button,
            rawRole: "button"
        )
        do {
            _ = try await reader.pin(element)
            Issue.record("expected ApprovedElementError.vanished")
        } catch let error as ApprovedElementError {
            guard case .vanished(let id) = error else {
                Issue.record("expected .vanished, got \(error)")
                return
            }
            #expect(id == element.id)
        } catch {
            Issue.record("expected ApprovedElementError, got \(error)")
        }
    }
}
