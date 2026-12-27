import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The recognizer of a session, and which of its sentences were heard since the screen last locked. A sentence waits for its turn after it
/// was read, and by then the screen may have locked, somebody be back and another microphone be open: only here is it known which one
/// heard it.
struct HeardSinceTheLock: SpeechToTextProvider {
    let base: any SpeechToTextProvider
    /// Nil while the screen is locked, and otherwise another one after each lock.
    let presence: @Sendable () -> Int?
    private let heard = OSAllocatedUnfairLock(initialState: (presence: 0, sentences: Set<UUID>()))

    init(base: any SpeechToTextProvider, presence: @escaping @Sendable () -> Int?) { (self.base, self.presence) = (base, presence) }

    var id: ProviderID { base.id }
    var kind: ProviderKind { base.kind }
    var displayName: String { base.displayName }
    var capabilities: Set<Capability> { base.capabilities }

    func supportedLocales() async -> [String] { await base.supportedLocales() }

    func has(_ sentence: Transcript) -> Bool { presence(of: sentence) != nil }
    /// The one it was heard in, while it lasts.
    func presence(of sentence: Transcript) -> Int? {
        let now = presence()
        return heard.withLock { $0.presence == now && $0.sentences.contains(sentence.id) ? now : nil }
    }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard let now = presence() else { throw CancellationError() }
        return Session(try await base.makeSession(locale: locale, format: format)) { [heard] sentence in
            heard.withLock {
                if $0.presence < now { $0 = (now, []) }
                if $0.presence == now { $0.sentences.insert(sentence) }
            }
        }
    }

    private final class Session: SpeechToTextSession {
        private let base: any SpeechToTextSession
        let transcripts: AsyncThrowingStream<Transcript, Error>
        var marksPauses: Bool { base.marksPauses }

        /// `heard` is told of a sentence before anybody gets it.
        init(_ base: any SpeechToTextSession, heard: @escaping @Sendable (UUID) -> Void) {
            let (transcripts, words) = AsyncThrowingStream<Transcript, Error>.makeStream()
            (self.base, self.transcripts) = (base, transcripts)
            let reading = Task { [source = base.transcripts] in
                do {
                    for try await sentence in source {
                        heard(sentence.id)
                        words.yield(sentence)
                    }
                    words.finish()
                } catch {
                    words.finish(throwing: error)
                }
            }
            words.onTermination = { _ in reading.cancel() }
        }

        func append(_ chunk: AudioChunk) async throws { try await base.append(chunk) }
        func finishInput() async throws { try await base.finishInput() }
        func cancel() async { await base.cancel() }
    }
}
