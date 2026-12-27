import Foundation

/// One file on its way to the disk, written in the pieces the network delivers.
///
/// `URLSession.bytes` hands the body over one byte at a time. For the 600 MB of the voice model that is 600 million turns of
/// an asynchronous loop, and on a fast line the loop, not the network, decided how long the download took.
///
/// Each piece is written before the next one is taken, so a slow disk does not pile the model up in memory. A fast line may
/// deliver many megabytes in one: they are written, and told, `step` by `step`, so the progress moves on any line.
final class ParakeetTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let step = 1024 * 1024

    private let task: URLSessionDataTask
    private let lock = NSLock()
    /// The rest is touched only with `lock`.
    private var answer: Result<URLResponse, any Error>?
    private var waitingForAnswer: CheckedContinuation<URLResponse, any Error>?
    private var goOn: ((URLSession.ResponseDisposition) -> Void)?
    private var file: FileHandle?
    private var writeError: (any Error)?
    private var end: Result<Void, any Error>?
    private var waitingForEnd: CheckedContinuation<Void, any Error>?
    private let pieces = AsyncStream<Int>.makeStream()

    init(_ request: URLRequest, in session: URLSession) {
        task = session.dataTask(with: request)
        super.init()
        task.delegate = self
    }

    /// Starts the transfer and waits for its headers. The body waits for ``write(to:)``.
    func response() async throws -> URLResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let known = lock.withLock {
                    if answer == nil { waitingForAnswer = continuation }
                    return answer
                }
                if let known { continuation.resume(with: known) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// Lets the body come, each piece straight to `file`. Yields how much was written, `step` at most each time.
    func write(to file: FileHandle) -> AsyncStream<Int> {
        let goOn = lock.withLock {
            self.file = file
            defer { self.goOn = nil }
            return self.goOn
        }
        goOn?(.allow)
        return pieces.stream
    }

    /// Returns once nothing more will be written; throws what stopped the transfer.
    func finished() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let known = lock.withLock {
                    if end == nil { waitingForEnd = continuation }
                    return end
                }
                if let known { continuation.resume(with: known) }
            }
        } onCancel: { task.cancel() }
    }

    func cancel() {
        let goOn = lock.withLock {
            defer { self.goOn = nil }
            return self.goOn
        }
        goOn?(.cancel)
        task.cancel()
    }

    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let waiting = lock.withLock {
            answer = .success(response)
            goOn = completionHandler
            defer { waitingForAnswer = nil }
            return waitingForAnswer
        }
        waiting?.resume(returning: response)
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let file = lock.withLock({ writeError == nil ? self.file : nil }) else { return }
        do {
            var rest = data
            while !rest.isEmpty {
                let part = rest.prefix(Self.step)
                try file.write(contentsOf: part)
                pieces.continuation.yield(part.count)
                rest = rest.dropFirst(Self.step)
            }
        } catch {
            lock.withLock { writeError = error }
            dataTask.cancel()
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (answering, ending, result) = lock.withLock {
            let result: Result<Void, any Error> = (writeError ?? error).map { .failure($0) } ?? .success(())
            end = result
            if answer == nil { answer = .failure(error ?? URLError(.badServerResponse)) }
            defer { (waitingForAnswer, waitingForEnd) = (nil, nil) }
            return (waitingForAnswer, waitingForEnd, result)
        }
        answering?.resume(throwing: error ?? URLError(.badServerResponse))
        ending?.resume(with: result)
        pieces.continuation.finish()
    }
}
