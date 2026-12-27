import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesLinux

@Suite("The arrow that shows where it acts", .timeLimit(.minutes(1)))
struct LinuxPointerGuideTests {
    private func guided(time: String, clock: RecordingClock = RecordingClock(), _ work: (WindowsPointerGuide) async -> Void) async -> [String] {
        let extensionOfGnome = FakeShell { $0 == "Arrow" ? time : "null" }
        let host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: extensionOfGnome.way))
        await work(WindowsPointerGuide(host: host, clock: clock))
        // The last thing asked, and so all before it.
        host.overlayHighlight(x: 1, y: 2, width: 3, height: 4, style: 2)
        await extensionOfGnome.wasAsked("Highlight")
        host.stop()
        return extensionOfGnome.everythingAsked.filter { $0.method == "Arrow" || $0.method == "Highlight" }.map { call in
            let whole = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))
            return whole.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    @Test("It is there, and drawn there, before the click; and nothing waits for the ring")
    func click() async throws {
        let clock = RecordingClock()
        let asked = await guided(time: "40", clock: clock) { guide in
            await guide.travel(to: Point(x: 10, y: 20))
            await guide.click()
            await guide.finish()
            await guide.waitForClickPulse()
        }
        #expect(clock.sleeps == [.milliseconds(56)])
        #expect(asked == [#"{"does":"travel","x":10,"y":20}"#, #"{"does":"click"}"#, #"{"does":"leave"}"#, #"{"height":4,"style":2,"width":3,"x":1,"y":2}"#])
    }

    @Test("Only the part of the last ring still to be drawn is waited for")
    func pulse() async {
        let clock = RecordingClock()
        _ = await guided(time: "0", clock: clock) { guide in
            await guide.travel(to: Point(x: 10, y: 20))
            await guide.click()
            #expect(clock.sleeps.isEmpty)
            try? await clock.sleep(for: .milliseconds(65))
            await guide.waitForClickPulse()
            await guide.waitForClickPulse()
            #expect(clock.sleeps == [.milliseconds(65), .milliseconds(135)])
            await guide.click()
            await guide.waitForClickPulse()
            #expect(clock.totalSlept == .milliseconds(400))
        }
    }

    @Test("A new destination or typing takes the place of the previous ring")
    func interruptedPulse() async {
        let clock = RecordingClock()
        _ = await guided(time: "0", clock: clock) { guide in
            await guide.travel(to: Point(x: 1, y: 2))
            await guide.click()
            await guide.travel(to: Point(x: 3, y: 4))
            await guide.waitForClickPulse()
            await guide.click()
            await guide.beginTyping(near: nil)
            await guide.waitForClickPulse()
            #expect(clock.sleeps.isEmpty)
        }
    }

    @Test("It is seen beside what is written, and no longer once the work was stopped")
    func stopped() async {
        let asked = await guided(time: "0") { guide in
            await guide.beginTyping(near: Point(x: 5, y: 6))
            let work = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                await guide.travel(to: Point(x: 1, y: 1))
                await guide.click()
                await guide.beginTyping(near: nil)
                await guide.finish()
            }
            await work.value
        }
        #expect(asked.dropLast() == [#"{"does":"type","x":5,"y":6}"#, #"{"does":"leave"}"#])
    }
}
