import Foundation

/// The session a transport sends on, changed for a new one when its connections died without a word.
///
/// A router that forgets a connection tells nobody: the session keeps it, and the next request waits on it for an answer that
/// cannot come. Measured on a Mac, three services, six turns (27/12/2026): 6.4–7.0 s on such a connection, 0.13–0.29 s on a
/// new one. The check is the HEAD that was sent anyway, as the panel opens and between uses, and it answers in 0.02–0.13 s.
final class LiveSession<Session: Sendable>: @unchecked Sendable {
    typealias Endpoint = ConnectionKeepAlive.Endpoint

    private let lock = NSLock()
    private var session: Session
    private var changeCount = 0
    private let open: @Sendable () -> Session
    private let answers: @Sendable (Session, Endpoint) async -> Bool
    private let patience: @Sendable () async throws -> Void

    /// `answers`: whether the service said anything on this session. `patience`: how long a check waits before it tries a new one.
    init(
        open: @escaping @Sendable () -> Session,
        answers: @escaping @Sendable (Session, Endpoint) async -> Bool,
        patience: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) {
        session = open()
        self.open = open
        self.answers = answers
        self.patience = patience
    }

    var current: Session { lock.withLock { session } }
    var changes: Int { lock.withLock { changeCount } }

    private enum Heard { case current, new, nobody, silence }

    /// Asks on the session in use. Silent past `patience`, it asks on a new one too, and the first to answer stays: on a slow
    /// network that is still the one in use, and with no network nothing changes.
    func check(_ endpoint: Endpoint) async {
        let (inUse, seen) = lock.withLock { (session, changeCount) }
        await withTaskGroup(of: Heard.self) { [answers, patience, open] group in
            defer { group.cancelAll() }
            group.addTask { await answers(inUse, endpoint) ? .current : .nobody }
            group.addTask { (try? await patience()) == nil ? .nobody : .silence }
            var new: Session?
            for await heard in group {
                switch heard {
                case .current: return
                case .nobody:
                    // It failed at once, which is an answer too: the session drops that connection by itself.
                    guard new != nil else { return }
                case .silence:
                    let opened = open()
                    new = opened
                    group.addTask { await answers(opened, endpoint) ? .new : .nobody }
                case .new:
                    guard let new else { return }
                    lock.withLock {
                        // Another check may have changed it meanwhile.
                        guard changeCount == seen else { return }
                        session = new
                        changeCount += 1
                    }
                    return
                }
            }
        }
    }
}
