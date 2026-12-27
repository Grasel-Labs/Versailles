import CLinux
import Synchronization

/// Runs tasks on the thread the answers of the bus arrive on.
///
/// Reading a window asks some ten questions about each element. With the tasks on the threads of Swift, every answer woke another
/// thread, and each of those one more to ask the next question: thousands of times in a reading, which took longer the more cores there were.
final class BusExecutor: TaskExecutor {
    static let shared = BusExecutor()

    private let waiting = Mutex<[UnownedJob]>([])

    private init() { SessionBus.startLoop() }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let isFirst = waiting.withLock { jobs in
            jobs.append(job)
            return jobs.count == 1
        }
        // The rest finds the loop awake already.
        if isFirst { g_idle_add_full(G_PRIORITY_DEFAULT, { _ in BusExecutor.shared.runWaiting() }, nil, nil) }
    }

    /// Only what was waiting: what these tasks bring on goes after the answers that came meanwhile.
    private func runWaiting() -> gboolean {
        let jobs = waiting.withLock { $0 }
        for job in jobs { job.runSynchronously(on: asUnownedTaskExecutor()) }
        return waiting.withLock { left in
            left.removeFirst(jobs.count)
            return left.isEmpty ? 0 : 1
        }
    }
}
