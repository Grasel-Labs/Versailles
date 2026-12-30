import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What a person with only Google's free key, or no text model at all, is told when a request cannot be done.
@Suite("Gemini-only problems")
struct GeminiOnlyProblemsTests {
    /// Google's answer to a wrong key, as measured on 22/12/2026: HTTP 400, not 401.
    private static let badKey = #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#

    private struct Refusing: HTTPTransport {
        let calls = Calls()
        final class Calls: @unchecked Sendable {
            private let lock = NSLock()
            private var total = 0
            var count: Int { lock.withLock { total } }
            func add() { lock.withLock { total += 1 } }
        }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            calls.add()
            return HTTPResponse(statusCode: 400, body: Data(GeminiOnlyProblemsTests.badKey.utf8))
        }
        func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
            calls.add()
            return AsyncThrowingStream {
                $0.finish(throwing: VersaillesError.http(status: 400, bodyPreview: GeminiOnlyProblemsTests.badKey))
            }
        }
    }

    private func isRefusedKey(_ error: any Error) -> Bool {
        if case .http(401, _)? = error as? VersaillesError { return true }
        return false
    }

    @Test func aWrongKeyIsARefusedKeyForTheTextModelAndIsAskedOnce() async {
        let transport = Refusing()
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-3.5-flash-lite", apiKey: Secret("wrong-key-000000")),
            transport: transport)
        let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("oi")])])
        do {
            for try await _ in generator.generate(request) {}
            Issue.record("expected a failure")
        } catch {
            #expect(isRefusedKey(error))
            #expect(SpokenMessages.textModelFailure(error, preferredLanguages: ["pt-BR"])?.contains("chave") == true)
            #expect(SpokenMessages.textModelFailure(error, preferredLanguages: ["en-US"])?.contains("key") == true)
        }
        #expect(transport.calls.count == 1)
    }

    @Test func aWrongKeyIsARefusedKeyForTheDecisionModel() async {
        let provider = GeminiDecisionProvider(
            configuration: .init(apiKey: Secret("wrong-key-000000")), transport: Refusing())
        do {
            _ = try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "utterance", value: .text("oi"))],
                questions: ["addressed": DecisionQuestion(instructions: "Addressed?", kind: .noul)]))
            Issue.record("expected a failure")
        } catch {
            #expect(isRefusedKey(error))
        }
    }

    @Test func theConnectionTestSaysTheKeyWasRefused() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("wrong-key-000000"), for: SecretRef(name: "provider.gemini.apiKey"))
        var entry = ConfiguredProvider.gemini()
        entry.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")
        let report = await ProviderConnectionTester(secretStore: secrets, transport: Refusing(), configuration: nil).test(entry)
        #expect(report.failure == .rejectedKey)
    }

    @Test func anyOtherRefusedRequestStaysA400() {
        #expect(GoogleKeyRefusal.status(400, body: #"{"error":{"message":"Invalid thinking level"}}"#) == 400)
        #expect(GoogleKeyRefusal.status(429, body: Self.badKey) == 429)
    }

    @Test(arguments: [["pt-BR"], ["en-US"]])
    func aLimitAndARefusedKeyHaveTheirOwnDecisionSentence(_ languages: [String]) {
        let limit = SpokenMessages.DecisionProblem(failure: VersaillesError.http(status: 429, bodyPreview: ""))
        let key = SpokenMessages.DecisionProblem(failure: VersaillesError.http(status: 401, bodyPreview: ""))
        let timeout = SpokenMessages.DecisionProblem(failure: VersaillesError.timeout)
        let other = SpokenMessages.DecisionProblem(failure: VersaillesError.network("off"))
        #expect(timeout == .timedOut)
        let sentences = [limit, key, timeout, other].map {
            SpokenMessages.decisionUnavailable($0, preferredLanguages: languages)
        }
        #expect(Set(sentences).count == 4)
    }

    /// A down decision service (5xx) is told as down, like the text model's sentence:
    /// never "check the key". One test per status, pt and en.
    @Test(arguments: [500, 502, 503, 504])
    func aDecisionServiceThatIsDownSaysSoForEachServerStatus(_ status: Int) {
        let problem = SpokenMessages.DecisionProblem(failure: VersaillesError.http(status: status, bodyPreview: ""))
        #expect(problem != .failed)
        let pt = SpokenMessages.decisionUnavailable(problem, preferredLanguages: ["pt-BR"])
        let en = SpokenMessages.decisionUnavailable(problem, preferredLanguages: ["en-US"])
        #expect(pt.contains("fora do ar"))
        #expect(!pt.contains("chave"))
        #expect(en.contains("is down right now"))
        #expect(!en.contains("key"))
    }

    /// A refused text request (400) has its own sentence, pointing at the model setting:
    /// the generic "service did not answer as expected" is never said for it.
    @Test(arguments: [["pt-BR"], ["en-US"]])
    func aRefusedTextRequest400SaysToCheckTheModel(_ languages: [String]) {
        let said = SpokenMessages.textModelFailure(
            VersaillesError.http(status: 400, bodyPreview: ""), preferredLanguages: languages)
        #expect(said != nil)
        if languages == ["pt-BR"] {
            #expect(said?.contains("O modelo de texto recusou o pedido") == true)
            #expect(said?.contains("Confira o modelo") == true)
            #expect(said?.contains("provedor") == false)
        } else {
            #expect(said?.contains("The text model refused the request") == true)
            #expect(said?.contains("Check the model") == true)
            #expect(said?.contains("provider") == false)
        }
    }

    @Test(arguments: [
        "context_length_exceeded",
        "prompt is too long: 215337 tokens > 200000 maximum",
        "maximum context length exceeded",
        "Request exceeds the maximum allowed number of bytes",
        "image data too large",
    ])
    func anOversizedTextRequestAsksForAShorterOne(_ body: String) {
        let error = VersaillesError.http(status: 400, bodyPreview: body)
        let pt = SpokenMessages.textModelFailure(error, preferredLanguages: ["pt-BR"])
        let en = SpokenMessages.textModelFailure(error, preferredLanguages: ["en-US"])
        #expect(pt == "O pedido ficou grande demais para o modelo de texto. Tente um pedido menor.", "body: \(body)")
        #expect(en == "The request was too long for the text model. Try a shorter one.", "body: \(body)")
    }

    @Test(arguments: [
        "content_policy_violation",
        #"{"error":{"code":"content_filter","message":"Your request was rejected as a result of our safety system."}}"#,
        "output blocked by safety filter",
    ])
    func aRefusedContentSaysTheContentWasNotAccepted(_ body: String) {
        let error = VersaillesError.http(status: 400, bodyPreview: body)
        let pt = SpokenMessages.textModelFailure(error, preferredLanguages: ["pt-BR"])
        let en = SpokenMessages.textModelFailure(error, preferredLanguages: ["en-US"])
        #expect(pt == "O modelo de texto não aceitou esse conteúdo.", "body: \(body)")
        #expect(en == "The text model did not accept this content.", "body: \(body)")
    }

    @Test(arguments: [
        "You have reached your organization spend limit",
        #"{"error":{"details":{"error_code":"enforced_spend_limit_reached"}}}"#,
        // A limit the person set in the Claude console comes as a 400, told apart only by these words.
        #"{"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified API usage limits."}}"#,
        #"{"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified workspace API usage limits."}}"#,
    ])
    func aSpendLimitUsesTheExistingLimitSentence(_ body: String) {
        let error = VersaillesError.http(status: 400, bodyPreview: body)
        let said = SpokenMessages.textModelFailure(error, preferredLanguages: ["pt-BR"])
        let limit = SpokenMessages.textModelFailure(VersaillesError.http(status: 429, bodyPreview: ""), preferredLanguages: ["pt-BR"])
        #expect(said == limit, "body: \(body)")
    }

    private let screen = AccessibilitySnapshot(
        app: AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 4_242),
        elements: [ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Enviar")],
        capturedAt: Date(), focusedElement: nil)

    /// "coloca <música>" opens the search locally; with no text model the hand-over used to say the text
    /// model had answered nothing.
    @Test func withoutATextModelTheHandOverSaysWhatIsMissing() async throws {
        let engine = TurnRouterEngine()
        let said = Transcript(id: UUID(), text: "coloca Clair de Lune pra tocar", isFinal: true, locale: "pt-BR",
                              startedAt: Date(), updatedAt: Date(), providerID: "test")
        var context = RoutingContext(snapshot: screen, iteration: 0, sessionOpen: true)
        context.plannerNote = PlayByName.resultsNote
        let stream = try #require(try await engine.continuePlanner(transcript: said, context: context))
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        guard case let .control(.appCannot(reason))? = steps.first, steps.count == 1 else {
            Issue.record("got \(steps)")
            return
        }
        #expect(reason == SpokenMessages.openedButNeedsTextModel())
    }
}
