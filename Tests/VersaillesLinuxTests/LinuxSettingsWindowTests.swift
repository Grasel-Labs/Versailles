import Testing
@testable import VersaillesLinux

@Suite("The settings window tells the app what is done in it")
struct LinuxSettingsWindowTests {
    /// A shell that says the lines, then stays open as the window does.
    private func window(saying lines: [String], heard: AsyncStream<String>.Continuation) throws -> LinuxSettingsWindow {
        try #require(LinuxSettingsWindow(command: ["/bin/sh", "-c", #"printf '%s\n' "$@"; exec cat"#, "sh"] + lines) { heard.yield($0) })
    }

    @Test("A held window is kept as held, and is not one more setting that changed", arguments: [true, false])
    func held(still: Bool) async throws {
        let (changes, heard) = AsyncStream.makeStream(of: String.self)
        let window = try window(saying: [#""held\t1""#] + (still ? [] : [#""held\t0""#]) + [#""voice.speak\t1""#], heard: heard)
        var each = changes.makeAsyncIterator()
        #expect(await each.next() == "voice.speak\t1")
        #expect(window.isHeld == still)
        window.close()
    }

    @Test("A window that ends without a word is closed for the app too, and one that said so is closed once", arguments: [[], [#""window.closed\t""#]] as [[String]])
    func ended(saying lines: [String]) async throws {
        let (changes, heard) = AsyncStream.makeStream(of: String.self)
        let window = try #require(LinuxSettingsWindow(command: ["/bin/sh", "-c", #"[ $# = 0 ] || printf '%s\n' "$@"; read _"#, "sh"] + lines) { heard.yield($0) })
        if !lines.isEmpty { #expect(await changes.first { _ in true } == "window.closed\t") }
        // The line it waits for: it leaves.
        window.tell(.init(close: true))
        if lines.isEmpty {
            #expect(await changes.first { _ in true } == "window.closed\t")
        } else {
            while window.isOpen { await Task.yield() }
            // The end of the program is told on another thread.
            try await Task.sleep(for: .milliseconds(50))
            heard.finish()
            #expect(await changes.first { _ in true } == nil)
        }
    }
}
