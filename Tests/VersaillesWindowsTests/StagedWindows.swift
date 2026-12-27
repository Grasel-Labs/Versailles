import CWinUIA
import Foundation
import Testing
import WinSDK

/// Windows of this process, out of the screen, on a thread of their own that answers for them.
final class Stage: @unchecked Sendable {
    private(set) var made: [HWND] = []

    init(_ make: @escaping @Sendable () -> [HWND?]) {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            registerStageClass()
            made = make().compactMap { $0 }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
        }
        ready.wait()
        waitUntilReadable()
    }

    /// UI Automation takes a moment to index a new window. Ask from this thread, while the window thread is already
    /// answering its messages; asking there before its message loop could wait forever for the answer it owes itself.
    private func waitUntilReadable() {
        guard let window = made.first else { return }
        let handle = UInt(bitPattern: window), started = ContinuousClock.now
        let deadline = started + .seconds(10)
        while ContinuousClock.now < deadline {
            // Depth 0 reads the window alone: the short check of whether UI Automation answers for it at all.
            if let text = versailles_uia_snapshot_for_window(handle, 1, 0, 0, 0, 0) {
                versailles_uia_free(text)
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        var title = [WCHAR](repeating: 0, count: 256)
        let count = GetWindowTextW(window, &title, Int32(title.count))
        let name = String(decoding: title.prefix(Int(count)), as: UTF16.self)
        let waited = ContinuousClock.now - started
        Issue.record("staged window \(name.isEmpty ? "(untitled)" : name) (HWND \(handle)) did not answer in \(waited)")
    }

    deinit { for window in made { PostMessageW(window, UINT(WM_CLOSE), 0, 0) } }
}

/// A real window, not a STATIC: UI Automation tells a STATIC as text, and then nothing inside it is read.
fileprivate func registerStageClass() {
    "VersaillesStage".withWide { name in
        var kind = WNDCLASSW()
        kind.lpszClassName = name
        kind.hInstance = GetModuleHandleW(nil)
        kind.lpfnWndProc = { window, message, wide, long in
            if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
            // The keys are for what is in it.
            if message == UINT(WM_SETFOCUS), let inside = GetWindow(window, UINT(GW_CHILD)) { SetFocus(inside) }
            return DefWindowProcW(window, message, wide, long)
        }
        RegisterClassW(&kind)
    }
}

extension Stage {
    /// `accessory`: as a menu is made, which nobody works in.
    static func top(_ title: String = "", accessory: Bool = false, shown: Bool = true, owner: HWND? = nil) -> HWND? {
        let style = accessory ? DWORD(WS_POPUP) : DWORD(WS_OVERLAPPEDWINDOW)
        let window = title.withWide { title in
            "VersaillesStage".withWide {
                CreateWindowExW(accessory ? DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE) : 0, $0, title, style, -9000, -9000, 300, 200,
                                owner, nil, GetModuleHandleW(nil), nil)
            }
        }
        if shown { ShowWindow(window, SW_SHOWNOACTIVATE) }
        return window
    }

    static func child(_ kind: String, _ text: String, of parent: HWND?, _ style: Int32 = 0) -> HWND? {
        let window = kind.withWide {
            CreateWindowExW(0, $0, nil, DWORD(WS_CHILD | WS_VISIBLE | style), 0, 0, 120, 40, parent, nil, GetModuleHandleW(nil), nil)
        }
        guard let window else { return nil }
        // An EDIT keeps only some tens of thousands of letters unless it is told otherwise, before the text is put in.
        if kind == "EDIT" { _ = SendMessageW(window, UINT(EM_SETLIMITTEXT), 0, 0) }
        text.withWide { _ = SetWindowTextW(window, $0) }
        return window
    }
}

extension String {
    func withWide<T>(_ body: (UnsafePointer<WCHAR>) -> T) -> T { withCString(encodedAs: UTF16.self, body) }
}
