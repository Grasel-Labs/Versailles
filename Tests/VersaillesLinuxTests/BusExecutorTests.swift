import CLinux
import Synchronization
import Testing
@testable import VersaillesLinux

struct BusExecutorTests {
    /// The loop of GLib belongs to the thread that runs it, and nobody else can take it.
    private static func isOnTheLoop() -> Bool { g_main_context_is_owner(nil) != 0 }

    @Test("many questions are asked from the thread their answers arrive on, and the answers keep their order")
    func onTheThreadOfTheBus() async {
        // More than go at once.
        let items = Array(0..<700)
        let answers = await AccessibilityBus.shared.together(items) { item in
            let before = Self.isOnTheLoop()
            await Task.yield()
            return (item, before, Self.isOnTheLoop())
        }
        #expect(answers.map(\.0) == items)
        #expect(answers.allSatisfy { $0.1 && $0.2 })
    }

    @Test("who asked goes on elsewhere: only the questions are on that thread")
    func leavesIt() async {
        _ = await AccessibilityBus.shared.together([1]) { $0 }
        #expect(!Self.isOnTheLoop())
    }

    @Test("tasks that come from many threads at once, and bring others, all run once")
    func everyOneRuns() async {
        let ran = Mutex(0)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    let inner = await AccessibilityBus.shared.together(Array(0..<40)) { item in
                        await AccessibilityBus.shared.together([0, 1, 2]) { _ in
                            await Task.yield()
                            ran.withLock { $0 += 1 }
                        }.count + item
                    }
                    #expect(inner == (0..<40).map { $0 + 3 })
                }
            }
        }
        #expect(ran.withLock { $0 } == 20 * 40 * 3)
    }
}
